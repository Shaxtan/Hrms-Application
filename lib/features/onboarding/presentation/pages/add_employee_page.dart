import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart' hide FormData, MultipartFile;
import 'package:image_picker/image_picker.dart';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/constants/employment_requirements.dart';
import '../../../../core/network/api_client.dart';
import '../../../../shared/widgets/shared_widgets.dart';
import '../../data/employee_api.dart';
import '../../domain/employee_models.dart';
// Used only to refresh the Dashboard and Employees tabs after a create.
import '../controllers/dashboard_controller.dart' show DashboardController;
import 'employee_controller.dart' show EmployeeController;
// Opens a hire the server says was already created (BRD §4.1 recovery).
import 'employee_edit_page.dart' show EmployeeEditPage;

// ═══════════════════════════════════════════════════════════════════════════════
// CREATION-ATTEMPT HELPERS (BRD §4.1 "A failed save, and saving again", ADR-082)
// ═══════════════════════════════════════════════════════════════════════════════

Map<String, dynamic>? _asMapOrNull(dynamic v) =>
    v is Map ? Map<String, dynamic>.from(v) : null;

/// A UTC timestamp from the server → "5:34 PM" in IST.
String _istClock(dynamic iso) {
  final t = DateTime.tryParse(iso?.toString() ?? '');
  if (t == null) return '';
  final ist = t.toUtc().add(const Duration(hours: 5, minutes: 30));
  final h = ist.hour % 12 == 0 ? 12 : ist.hour % 12;
  final m = ist.minute.toString().padLeft(2, '0');
  return '$h:$m ${ist.hour < 12 ? 'AM' : 'PM'}';
}

/// The notice for an unfinished attempt, in the server's own wording. Used
/// where the server sends the object without a ready-made message (the live
/// checks); the save's 409 carries `message`, which is shown as-is.
String unfinishedAttemptText(Map<String, dynamic> ua) {
  final at = _istClock(ua['startedAt']);
  final atPart = at.isEmpty ? '' : ' at $at';
  if (ua['mine'] == true) {
    return "You started adding this person$atPart and it didn't finish.";
  }
  final name = (ua['startedByName'] ?? '').toString().trim();
  final by = _istClock(ua['clearsBy']);
  return '${name.isEmpty ? 'Someone' : name} started adding this person'
      "$atPart and hasn't finished."
      '${by.isEmpty ? '' : ' It clears by itself by about $by.'}';
}

// ═══════════════════════════════════════════════════════════════════════════════
// DATE HELPERS — display is DD-MM-YYYY; API payload is YYYY-MM-DD
// ═══════════════════════════════════════════════════════════════════════════════

/// Convert display text (DD-MM-YYYY) → API value (YYYY-MM-DD).
/// Returns the original string unchanged if it doesn't match the pattern.
String _toApi(String display) {
  if (display.length != 10) return display;
  final parts = display.split('-');
  if (parts.length != 3) return display;
  // DD-MM-YYYY  → parts[0]=DD, parts[1]=MM, parts[2]=YYYY
  if (parts[2].length == 4) {
    return '${parts[2]}-${parts[1]}-${parts[0]}';
  }
  return display;
}

/// A TextInputFormatter that keeps the cursor at the end and auto-inserts
/// dashes so the user can type DD-MM-YYYY without pressing '-' themselves.
class _DateFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    // Strip everything that is not a digit
    final digits = newValue.text.replaceAll(RegExp(r'[^0-9]'), '');
    final buf = StringBuffer();
    for (int i = 0; i < digits.length && i < 8; i++) {
      if (i == 2 || i == 4) buf.write('-');
      buf.write(digits[i]);
    }
    final result = buf.toString();
    return TextEditingValue(
      text: result,
      selection: TextSelection.collapsed(offset: result.length),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// CONTROLLER — real API: multi-step create + side-steps
// ═══════════════════════════════════════════════════════════════════════════════
class AddEmployeeController extends GetxController {
  final formKey = GlobalKey<FormState>();

  final expandedSections = <int>{0, 1}.obs;
  final employmentType = 'CONTRACT'.obs;
  final aadhaarConsentGiven = false.obs;
  final genderValue = ''.obs;
  final maritalStatusValue = ''.obs;
  // Dropdown selections. The chosen value is also written into
  // bloodGroupController / casteController, which the API payload reads.
  final bloodGroupValue = ''.obs;
  final casteValue = ''.obs;
  final bankNameValue = ''.obs;
  final profilePicture = Rxn<File>();
  final profilePictureBytes = Rxn<List<int>>(); // web-safe raw bytes
  final profilePictureName = ''.obs;
  final documents = <String, File>{}.obs;
  final documentBytes = <String, List<int>>{}.obs; // web-safe raw bytes
  final documentNames = <String, String>{}.obs;
  final submitting = false.obs;
  final missingFields = <String>[].obs;
  final missingDocs = <String>[].obs;

  // "Current address same as permanent" toggle
  final sameAsPermAddress = false.obs;

  // Family members (staged locally until submit)
  final familyMembers = <Map<String, dynamic>>[].obs;
  // Emergency contacts (staged locally until submit)
  final emergencyContacts = <Map<String, dynamic>>[].obs;
  // Step results for progress display
  final stepResults = <String, Map<String, dynamic>>{}.obs;
  final createdEmployeeId = Rxn<int>();
  final createdEmployee = Rxn<Map<String, dynamic>>();

  // ── Creation attempt (BRD §4.1, ADR-082) ──────────────────────────────────
  // One random key per attempt to add a person. Sent with the save and both
  // live checks, so a retry REPLACES this form's own unfinished draft on the
  // server instead of failing with "already exists", and the live checks
  // never report the form's own draft as a duplicate.
  //  • The same key is kept for every retry of the save.
  //  • A new key is made only when the attempt has ENDED (finished, discarded
  //    or cleared) — and only when the next save starts, never at finish (a
  //    new key at once would make the live checks flag the hire just made).
  //  • It is saved with the local draft, so it survives the app being killed.
  String _attemptKey = _newAttemptKey();
  bool _attemptEnded = false;

  /// Set while a draft exists on the server that was saved but not finished
  /// (finish failed or got no answer). Drives the "Cancel this hire" bar.
  final unfinishedDraftId = Rxn<int>();
  final discarding = false.obs;

  // The unfinished draft holding a value, as the live checks report it.
  final aadhaarUnfinished = Rxn<Map<String, dynamic>>();
  final emailUnfinished = Rxn<Map<String, dynamic>>();
  final phoneUnfinished = Rxn<Map<String, dynamic>>();

  /// UUID v4 (max 64 chars — this is 36), without an extra package.
  static String _newAttemptKey() {
    final r = Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40; // version 4
    b[8] = (b[8] & 0x3f) | 0x80; // RFC 4122 variant
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-'
        '${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  // ── Live availability / dedup checks (fire as the user types) ─────────────
  // Aadhaar: IDLE | CHECKING | NONE | ACTIVE_DUPLICATE | PENDING_DUPLICATE
  //          | REHIRE | ARCHIVED | ERROR  (mirrors the web collision cases)
  final aadhaarCheckState = 'IDLE'.obs;
  final aadhaarExisting = Rxn<Map<String, dynamic>>();
  // Email / Phone: IDLE | CHECKING | AVAILABLE | TAKEN | ERROR
  final emailCheckState = 'IDLE'.obs;
  final phoneCheckState = 'IDLE'.obs;

  // IFSC directory lookup: IDLE | CHECKING | FOUND | NOT_FOUND | ERROR
  final ifscCheckState = 'IDLE'.obs;
  final ifscDetails = Rxn<Map<String, dynamic>>();

  Timer? _aadhaarDebounce;
  Timer? _emailDebounce;
  Timer? _phoneDebounce;
  Timer? _ifscDebounce;
  // Stale-response guards: a slow older response can't overwrite a newer one.
  int _aadhaarSeq = 0, _emailSeq = 0, _phoneSeq = 0, _ifscSeq = 0;
  static final _emailRe = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');
  // Same rule the web portal validates with: AAAA0XXXXXX (11 chars).
  static final _ifscRe = RegExp(r'^[A-Z]{4}0[A-Z0-9]{6}$');

  /// Bank options for the Bank Name dropdown. Lives on the controller so the
  /// IFSC auto-fill can map an API bank name onto one of these entries.
  static const bankOptions = [
    'State Bank of India',
    'HDFC Bank',
    'ICICI Bank',
    'Axis Bank',
    'Kotak Mahindra Bank',
    'Punjab National Bank',
    'Bank of Baroda',
    'Canara Bank',
    'Union Bank of India',
    'IndusInd Bank',
    'Yes Bank',
    'IDFC First Bank',
    'Federal Bank',
    'South Indian Bank',
    'Other',
  ];

  final _api = EmployeeApi();

  // Text controllers
  // ── Job Details dropdowns (API-driven) ────────────────────────────────────
  final clients = <ClientCompany>[].obs;
  final branches = <Branch>[].obs;
  final departments = <Department>[].obs;
  final designations = <Designation>[].obs;
  final loadingDropdowns = false.obs;
  final loadingBranchDepts = false.obs;
  final selectedClientId = Rxn<int>();
  final selectedBranchId = Rxn<int>();
  final selectedDepartmentId = Rxn<int>();
  final selectedDesignationId = Rxn<int>();

  final aadhaarController = TextEditingController();
  final fullNameController = TextEditingController();
  final fatherHusbandNameController = TextEditingController();
  final motherNameController = TextEditingController();
  final emailController = TextEditingController();
  final phoneController = TextEditingController();
  final secondaryPhoneController = TextEditingController();
  // NOTE: dobController stores DD-MM-YYYY for display; _toApi() converts before sending.
  final dobController = TextEditingController();
  final bloodGroupController = TextEditingController();
  final casteController = TextEditingController();
  final permanentAddressController = TextEditingController();
  final currentAddressController = TextEditingController();
  // NOTE: joiningDateController and confirmationDateController store DD-MM-YYYY.
  final joiningDateController = TextEditingController();
  final confirmationDateController = TextEditingController();
  final clientController = TextEditingController();
  final branchController = TextEditingController();
  final departmentController = TextEditingController();
  final designationController = TextEditingController();
  final bankAccountController = TextEditingController();
  final ifscController = TextEditingController();
  // Auto-filled from the IFSC lookup; stays editable.
  final bankBranchController = TextEditingController();
  final panController = TextEditingController();
  final uanController = TextEditingController();
  final pfController = TextEditingController();
  final esicController = TextEditingController();

  // ── Local draft persistence ───────────────────────────────────────────────
  // Typed fields + simple dropdown selections are saved to secure storage
  // (debounced) as the user edits, and reloaded when the page is reopened, so
  // the form survives an interruption (a call, backgrounding, navigating away
  // and back) and only goes blank on a manual Reset or a successful create.
  // NOTE: photo/documents and the cascading Job Details dropdowns are not
  // persisted — only the fields the user types plus the standalone dropdowns.
  static const _storage = FlutterSecureStorage();
  static const _draftKey = 'add_employee_draft_v1';
  bool _draftLoaded = false;
  Timer? _draftDebounce;

  /// The text fields that are saved/restored, keyed by a stable draft key.
  Map<String, TextEditingController> get _draftFields => {
        'aadhaar': aadhaarController,
        'fullName': fullNameController,
        'fatherHusbandName': fatherHusbandNameController,
        'motherName': motherNameController,
        'email': emailController,
        'phone': phoneController,
        'secondaryPhone': secondaryPhoneController,
        'dob': dobController,
        'bloodGroup': bloodGroupController,
        'caste': casteController,
        'permanentAddress': permanentAddressController,
        'currentAddress': currentAddressController,
        'joiningDate': joiningDateController,
        'confirmationDate': confirmationDateController,
        'bankAccount': bankAccountController,
        'ifsc': ifscController,
        'bankBranch': bankBranchController,
        'pan': panController,
        'uan': uanController,
        'pf': pfController,
        'esic': esicController,
      };

  // Confirmation date disabled for now — uncomment to restore.
  // bool _confirmationTouched = false;

  @override
  void onInit() {
    super.onInit();
    ever(employmentType, (_) => recomputeMissing());
    ever(documents, (_) => recomputeMissing());
    ever(profilePicture, (_) => recomputeMissing());
    ever(genderValue, (_) => recomputeMissing());
    ever(maritalStatusValue, (_) => recomputeMissing());
    ever(bankNameValue, (_) => recomputeMissing());
    ever(aadhaarConsentGiven, (_) => recomputeMissing());
    // Family Members is mandatory — re-check whenever one is added/removed.
    ever(familyMembers, (_) => recomputeMissing());

    // ── Job Details reactive wiring ────────────────────────────────────────
    _loadDropdowns();
    ever<int?>(selectedClientId, (id) {
      // Client changed → clear dependent selections
      selectedBranchId.value = null;
      selectedDepartmentId.value = null;
      departments.clear();
      clientController.text = _lookupClientName(id);
      recomputeMissing();
    });
    ever<int?>(selectedBranchId, (id) {
      selectedDepartmentId.value = null;
      departments.clear();
      branchController.text = _lookupBranchName(id);
      if (id != null) _loadEffectiveDepartments(id);
      recomputeMissing();
    });
    ever<int?>(selectedDepartmentId, (id) {
      departmentController.text = _lookupDepartmentName(id);
      recomputeMissing();
    });
    ever<int?>(selectedDesignationId, (id) {
      designationController.text = _lookupDesignationName(id);
      recomputeMissing();
    });

    // ── Uppercase + length rules, enforced on the controllers themselves ──
    // These work regardless of whether AppTextField forwards inputFormatters.
    _forceUpper(fullNameController);
    _forceUpper(fatherHusbandNameController);
    _forceUpper(motherNameController);
    _forceUpper(bloodGroupController);
    _forceUpper(casteController);
    _forceUpper(permanentAddressController);
    _forceUpper(currentAddressController);
    _forceUpper(pfController);
    _forceUpper(ifscController, maxLength: 11, alphaNumOnly: true);
    _forceUpper(panController, maxLength: 10, alphaNumOnly: true);
    _digitsOnly(uanController, maxLength: 12); // UAN = 12 digits
    _digitsOnly(esicController, maxLength: 10); // ESIC = 10 digits
    // Mobile numbers: 10 digits. These two already pass inputFormatters to
    // AppTextField, but — exactly as the UAN/ESIC comment above says — that
    // only bites if AppTextField forwards them. Enforcing on the controller
    // makes the cap hold either way.
    _digitsOnly(phoneController, maxLength: 10);
    _digitsOnly(secondaryPhoneController, maxLength: 10);

    // ── DD-MM-YYYY mask on every date field (typed input) ──────────────
    _dateMask(dobController);
    _dateMask(joiningDateController);
    // Confirmation date disabled for now — uncomment to restore.
    // _dateMask(confirmationDateController);

    // Permanent address → copy into current ONLY while the
    // "same as permanent" checkbox is ticked. Unticked = fully independent.
    permanentAddressController.addListener(() {
      if (sameAsPermAddress.value &&
          currentAddressController.text != permanentAddressController.text) {
        currentAddressController.text = permanentAddressController.text;
      }
    });

    // While ticked, current address is locked to permanent address.
    currentAddressController.addListener(() {
      if (sameAsPermAddress.value &&
          currentAddressController.text != permanentAddressController.text) {
        currentAddressController.text = permanentAddressController.text;
      }
    });

    // Checkbox ticked → copy permanent into current.
    // Checkbox unticked → clear current so a different address can be typed.
    ever(sameAsPermAddress, (bool same) {
      currentAddressController.text =
          same ? permanentAddressController.text : '';
      recomputeMissing();
    });

    // Confirmation date disabled for now — uncomment to restore.
    // While disabled, confirmationDateController stays empty, so the
    // existing payload sends 'confirmationDate': null.
    // // Joining date → auto-set confirmation date (+6 months).
    // // The controllers now store DD-MM-YYYY, so parse accordingly.
    // joiningDateController.addListener(() {
    //   if (_confirmationTouched) return;
    //   final apiDate = _toApi(joiningDateController.text);
    //   final joining = DateTime.tryParse(apiDate);
    //   if (joining == null) return;
    //   final confirm = DateTime(joining.year, joining.month + 6, joining.day);
    //   final pad = (int n) => n.toString().padLeft(2, '0');
    //   // Store in DD-MM-YYYY
    //   confirmationDateController.text =
    //       '${pad(confirm.day)}-${pad(confirm.month)}-${confirm.year}';
    // });

    // Live availability checks — fire (debounced) as the user types, so a
    // duplicate Aadhaar / phone / email surfaces immediately instead of only
    // at create time.
    aadhaarController.addListener(_onAadhaarChanged);
    emailController.addListener(_onEmailChanged);
    phoneController.addListener(_onPhoneChanged);
    ifscController.addListener(_onIfscChanged);

    // Restore any saved draft, then start auto-saving on change.
    _restoreDraft();
  }

  // ── Draft save / restore ──────────────────────────────────────────────────
  /// Loads a saved draft (if any) into the form, then wires up auto-save.
  Future<void> _restoreDraft() async {
    try {
      final raw = await _storage.read(key: _draftKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) _applyDraft(decoded);
      }
    } catch (_) {
      // Corrupt/unreadable draft — ignore and start clean.
    }
    _draftLoaded = true;
    _wireDraftAutosave();
    recomputeMissing();
  }

  /// Populates the form from a decoded draft map. Only non-cascading fields are
  /// restored, so the Job Details reactive wiring is never fought.
  void _applyDraft(Map<String, dynamic> m) {
    // The attempt key travels with the unsaved form (app killed/restarted), so
    // saving again still replaces this form's own unfinished draft.
    final attemptKey = m['creationAttemptKey'];
    if (attemptKey is String &&
        attemptKey.isNotEmpty &&
        attemptKey.length <= 64) {
      _attemptKey = attemptKey;
    }
    _draftFields.forEach((key, controller) {
      final v = m[key];
      if (v is String) controller.text = v;
    });
    final employment = m['employmentType'];
    if (employment is String && employment.isNotEmpty) {
      employmentType.value = employment;
    }
    final consent = m['aadhaarConsentGiven'];
    if (consent is bool) aadhaarConsentGiven.value = consent;
    final gender = m['gender'];
    if (gender is String) genderValue.value = gender;
    final marital = m['maritalStatus'];
    if (marital is String) maritalStatusValue.value = marital;
    final bg = m['bloodGroupValue'];
    if (bg is String) bloodGroupValue.value = bg;
    final caste = m['casteValue'];
    if (caste is String) casteValue.value = caste;
    final bank = m['bankName'];
    if (bank is String) bankNameValue.value = bank;
    final fam = m['familyMembers'];
    if (fam is List) {
      familyMembers.assignAll(
          fam.map((e) => Map<String, dynamic>.from(e as Map)).toList());
    }
    final emg = m['emergencyContacts'];
    if (emg is List) {
      emergencyContacts.assignAll(
          emg.map((e) => Map<String, dynamic>.from(e as Map)).toList());
    }
  }

  /// Attaches listeners that debounce-save the draft whenever a saved field
  /// changes. Called once, after the initial restore, so loading never
  /// triggers a save.
  void _wireDraftAutosave() {
    for (final c in _draftFields.values) {
      c.addListener(_scheduleDraftSave);
    }
    ever(employmentType, (_) => _scheduleDraftSave());
    ever(aadhaarConsentGiven, (_) => _scheduleDraftSave());
    ever(genderValue, (_) => _scheduleDraftSave());
    ever(maritalStatusValue, (_) => _scheduleDraftSave());
    ever(bloodGroupValue, (_) => _scheduleDraftSave());
    ever(casteValue, (_) => _scheduleDraftSave());
    ever(bankNameValue, (_) => _scheduleDraftSave());
    ever(familyMembers, (_) => _scheduleDraftSave());
    ever(emergencyContacts, (_) => _scheduleDraftSave());
  }

  void _scheduleDraftSave() {
    if (!_draftLoaded) return;
    _draftDebounce?.cancel();
    _draftDebounce = Timer(const Duration(milliseconds: 350), _saveDraftNow);
  }

  Future<void> _saveDraftNow() async {
    if (!_draftLoaded) return;
    try {
      final m = <String, dynamic>{};
      _draftFields.forEach((key, c) => m[key] = c.text);
      m['employmentType'] = employmentType.value;
      m['aadhaarConsentGiven'] = aadhaarConsentGiven.value;
      m['gender'] = genderValue.value;
      m['maritalStatus'] = maritalStatusValue.value;
      m['bloodGroupValue'] = bloodGroupValue.value;
      m['casteValue'] = casteValue.value;
      m['bankName'] = bankNameValue.value;
      m['familyMembers'] = familyMembers.toList();
      m['emergencyContacts'] = emergencyContacts.toList();
      m['creationAttemptKey'] = _attemptKey;
      await _storage.write(key: _draftKey, value: jsonEncode(m));
    } catch (_) {
      // Best-effort — never block the UI on a failed write.
    }
  }

  /// Clears the whole form (fields, dropdowns, staged lists, photo/docs) and
  /// deletes the saved draft. Wired to the Reset button.
  Future<void> resetForm() async {
    _draftDebounce?.cancel();
    for (final c in _draftFields.values) {
      c.clear();
    }
    clientController.clear();
    branchController.clear();
    departmentController.clear();
    designationController.clear();

    employmentType.value = 'CONTRACT';
    aadhaarConsentGiven.value = false;
    genderValue.value = '';
    maritalStatusValue.value = '';
    bloodGroupValue.value = '';
    casteValue.value = '';
    bankNameValue.value = '';
    sameAsPermAddress.value = false;

    selectedClientId.value = null;
    selectedBranchId.value = null;
    selectedDepartmentId.value = null;
    selectedDesignationId.value = null;

    familyMembers.clear();
    emergencyContacts.clear();

    profilePicture.value = null;
    profilePictureBytes.value = null;
    profilePictureName.value = '';
    documents.clear();
    documentBytes.clear();
    documentNames.clear();

    aadhaarCheckState.value = 'IDLE';
    aadhaarExisting.value = null;
    emailCheckState.value = 'IDLE';
    phoneCheckState.value = 'IDLE';
    ifscCheckState.value = 'IDLE';
    ifscDetails.value = null;

    // A cleared form is a new attempt. Any draft already on the server stays
    // until it is discarded or clears by itself; if the same person is
    // entered again the save names it and offers to discard it.
    _attemptKey = _newAttemptKey();
    _attemptEnded = false;
    unfinishedDraftId.value = null;
    aadhaarUnfinished.value = null;
    emailUnfinished.value = null;
    phoneUnfinished.value = null;

    try {
      await _storage.delete(key: _draftKey);
    } catch (_) {}
    recomputeMissing();
  }

  // ── Input rules (controller-level) ────────────────────────────────────────
  /// Forces the controller's text to UPPERCASE as the user types. Optionally
  /// strips anything that is not A-Z / 0-9 and hard-caps the length.
  void _forceUpper(TextEditingController c,
      {int? maxLength, bool alphaNumOnly = false}) {
    c.addListener(() {
      final old = c.value;
      var text = old.text.toUpperCase();
      if (alphaNumOnly) text = text.replaceAll(RegExp(r'[^A-Z0-9]'), '');
      if (maxLength != null && text.length > maxLength) {
        text = text.substring(0, maxLength);
      }
      if (text == old.text) return;
      if (text.length == old.text.length) {
        // Only the letter case changed — keep cursor and IME state as-is.
        c.value = old.copyWith(text: text);
      } else {
        final removed = old.text.length - text.length;
        final offset =
            (old.selection.baseOffset - removed).clamp(0, text.length).toInt();
        c.value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: offset),
        );
      }
    });
  }

  /// Keeps only digits 0-9 in the controller and hard-caps the length.
  /// Used for UAN (12) and ESIC (10). Works regardless of whether
  /// AppTextField forwards inputFormatters.
  void _digitsOnly(TextEditingController c, {required int maxLength}) {
    c.addListener(() {
      final old = c.value;
      var text = old.text.replaceAll(RegExp(r'[^0-9]'), '');
      if (text.length > maxLength) text = text.substring(0, maxLength);
      if (text == old.text) return;
      final removed = old.text.length - text.length;
      final offset =
          (old.selection.baseOffset - removed).clamp(0, text.length).toInt();
      c.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: offset),
      );
    });
  }

  /// Keeps a date field in DD-MM-YYYY form while typing — digits only,
  /// dashes inserted automatically after DD and MM, max 8 digits.
  void _dateMask(TextEditingController c) {
    c.addListener(() {
      final old = c.text;
      final digits = old.replaceAll(RegExp(r'[^0-9]'), '');
      final buf = StringBuffer();
      for (int i = 0; i < digits.length && i < 8; i++) {
        if (i == 2 || i == 4) buf.write('-');
        buf.write(digits[i]);
      }
      final text = buf.toString();
      if (text == old) return;
      c.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    });
  }

  // ── Live-check handlers ────────────────────────────────────────────────────
  void _onAadhaarChanged() {
    _aadhaarDebounce?.cancel();
    final v = aadhaarController.text.trim();
    if (v.length != 12) {
      aadhaarCheckState.value = 'IDLE';
      aadhaarExisting.value = null;
      aadhaarUnfinished.value = null;
      return;
    }
    aadhaarCheckState.value = 'CHECKING';
    final seq = ++_aadhaarSeq;
    _aadhaarDebounce = Timer(const Duration(milliseconds: 500), () async {
      try {
        final res = await _api.checkAadhaar(v, creationAttemptKey: _attemptKey);
        if (seq != _aadhaarSeq) return; // superseded
        final d = (res['data'] as Map<String, dynamic>?) ?? {};
        // New case: held by an unfinished draft, not an employee
        // (`existing` null, `unfinishedAttempt` set).
        final ua = _asMapOrNull(d['unfinishedAttempt']);
        aadhaarUnfinished.value = ua;
        if (d['collisionCase'] == 'UNFINISHED_ATTEMPT') {
          aadhaarCheckState.value = 'UNFINISHED_ATTEMPT';
          aadhaarExisting.value = null;
        } else if (d['exists'] != true) {
          aadhaarCheckState.value = 'NONE';
          aadhaarExisting.value = null;
        } else {
          aadhaarCheckState.value = (d['collisionCase'] ?? 'NONE').toString();
          aadhaarExisting.value = d['existing'] as Map<String, dynamic>?;
        }
      } catch (_) {
        if (seq != _aadhaarSeq) return;
        // Never trap the user on a check failure — submit-time check is the net.
        aadhaarCheckState.value = 'ERROR';
      }
    });
  }

  void _onEmailChanged() {
    _emailDebounce?.cancel();
    final v = emailController.text.trim();
    if (v.isEmpty || !_emailRe.hasMatch(v)) {
      emailCheckState.value = 'IDLE'; // skip half-typed input
      emailUnfinished.value = null;
      return;
    }
    emailCheckState.value = 'CHECKING';
    final seq = ++_emailSeq;
    _emailDebounce = Timer(const Duration(milliseconds: 500), () async {
      try {
        final res = await _api
            .checkAvailability({'email': v, 'creationAttemptKey': _attemptKey});
        if (seq != _emailSeq) return;
        final d = (res['data'] as Map<String, dynamic>?) ?? {};
        // Held by an unfinished draft (not an employee) → its own notice,
        // never "already in use".
        final ua = _asMapOrNull(d['unfinishedAttempt']);
        emailUnfinished.value = ua;
        emailCheckState.value = ua != null
            ? 'UNFINISHED'
            : (d['emailTaken'] == true ? 'TAKEN' : 'AVAILABLE');
      } catch (_) {
        if (seq != _emailSeq) return;
        emailCheckState.value = 'ERROR';
      }
    });
  }

  void _onPhoneChanged() {
    _phoneDebounce?.cancel();
    final v = phoneController.text.trim();
    if (v.length != 10) {
      phoneCheckState.value = 'IDLE';
      phoneUnfinished.value = null;
      return;
    }
    phoneCheckState.value = 'CHECKING';
    final seq = ++_phoneSeq;
    _phoneDebounce = Timer(const Duration(milliseconds: 500), () async {
      try {
        final res = await _api
            .checkAvailability({'phone': v, 'creationAttemptKey': _attemptKey});
        if (seq != _phoneSeq) return;
        final d = (res['data'] as Map<String, dynamic>?) ?? {};
        final ua = _asMapOrNull(d['unfinishedAttempt']);
        phoneUnfinished.value = ua;
        phoneCheckState.value = ua != null
            ? 'UNFINISHED'
            : (d['phoneTaken'] == true ? 'TAKEN' : 'AVAILABLE');
      } catch (_) {
        if (seq != _phoneSeq) return;
        phoneCheckState.value = 'ERROR';
      }
    });
  }

  // ── IFSC directory lookup ────────────────────────────────────────────────
  // Fires once the field holds a well-formed IFSC (AAAA0XXXXXX). On a hit the
  // bank name and branch are filled in for the user; both stay editable.
  void _onIfscChanged() {
    _ifscDebounce?.cancel();
    final v = ifscController.text.trim().toUpperCase();
    if (!_ifscRe.hasMatch(v)) {
      // Half-typed or invalid — clear any previous result so a stale bank
      // name can't linger next to a different code.
      ifscCheckState.value = 'IDLE';
      ifscDetails.value = null;
      return;
    }
    ifscCheckState.value = 'CHECKING';
    final seq = ++_ifscSeq;
    _ifscDebounce = Timer(const Duration(milliseconds: 500), () async {
      try {
        final d = await _api.verifyIfsc(v);
        if (seq != _ifscSeq) return;
        if (d.isEmpty) {
          ifscCheckState.value = 'NOT_FOUND';
          ifscDetails.value = null;
          return;
        }
        ifscDetails.value = d;
        ifscCheckState.value = 'FOUND';
        _applyIfscDetails(d);
      } on DioException catch (e) {
        if (seq != _ifscSeq) return;
        // 404 = IFSC genuinely not in the directory; anything else is a
        // transport/server problem the user shouldn't be blamed for.
        ifscCheckState.value =
            e.response?.statusCode == 404 ? 'NOT_FOUND' : 'ERROR';
        ifscDetails.value = null;
      } catch (_) {
        if (seq != _ifscSeq) return;
        ifscCheckState.value = 'ERROR';
        ifscDetails.value = null;
      }
    });
  }

  /// Fill Bank Name + Branch Name from a successful lookup.
  void _applyIfscDetails(Map<String, dynamic> d) {
    final branch = (d['branchName'] ?? '').toString().trim();
    if (branch.isNotEmpty) bankBranchController.text = branch;

    final apiBank = (d['bankName'] ?? '').toString().trim();
    if (apiBank.isEmpty) return;
    // The dropdown is a fixed list, so map the API's name onto an entry.
    // Exact match first, then a loose contains match ("State Bank of India"
    // vs "STATE BANK OF INDIA"), else fall back to 'Other' so the required
    // field is still satisfied.
    final lower = apiBank.toLowerCase();
    final match = bankOptions.firstWhere(
      (b) => b.toLowerCase() == lower,
      orElse: () => bankOptions.firstWhere(
        (b) =>
            b != 'Other' &&
            (lower.contains(b.toLowerCase()) ||
                b.toLowerCase().contains(lower)),
        orElse: () => 'Other',
      ),
    );
    bankNameValue.value = match;
    recomputeMissing();
  }

  /// One-line summary shown under the IFSC field, mirroring the web portal:
  /// "State Bank of India · HAJIGANJ, PATNA (BIHAR)".
  String get ifscSummary {
    final d = ifscDetails.value;
    if (d == null) return '';
    final bank = (d['bankName'] ?? '').toString().trim();
    final branch = (d['branchName'] ?? '').toString().trim();
    final city = (d['city'] ?? '').toString().trim();
    final state = (d['state'] ?? '').toString().trim();
    final where = [
      if (branch.isNotEmpty) branch,
      if (city.isNotEmpty) city,
    ].join(', ');
    final tail = state.isNotEmpty ? '$where ($state)' : where;
    if (bank.isEmpty) return tail;
    return tail.isEmpty ? bank : '$bank · $tail';
  }

  @override
  void onClose() {
    _aadhaarDebounce?.cancel();
    _emailDebounce?.cancel();
    _phoneDebounce?.cancel();
    _ifscDebounce?.cancel();
    _draftDebounce?.cancel();
    for (final c in [
      bankBranchController,
      aadhaarController,
      fullNameController,
      fatherHusbandNameController,
      motherNameController,
      emailController,
      phoneController,
      secondaryPhoneController,
      dobController,
      bloodGroupController,
      casteController,
      permanentAddressController,
      currentAddressController,
      joiningDateController,
      confirmationDateController,
      clientController,
      branchController,
      departmentController,
      designationController,
      bankAccountController,
      ifscController,
      panController,
      uanController,
      pfController,
      esicController,
    ]) {
      c.dispose();
    }
    super.onClose();
  }

  void toggleSection(int i) {
    if (expandedSections.contains(i)) {
      expandedSections.remove(i);
    } else {
      expandedSections.add(i);
    }
  }

  // ── Dropdown loaders ──────────────────────────────────────────────────────
  Future<void> _loadDropdowns() async {
    loadingDropdowns.value = true;
    try {
      final results = await Future.wait([
        _api.getClientCompanies(),
        _api.getBranches(),
        _api.getDesignations(),
      ]);
      clients.assignAll(results[0] as List<ClientCompany>);
      branches.assignAll(results[1] as List<Branch>);
      designations.assignAll(results[2] as List<Designation>);
    } catch (_) {
      // Non-fatal — dropdowns just stay empty and user gets an empty menu
    } finally {
      loadingDropdowns.value = false;
    }
  }

  Future<void> _loadEffectiveDepartments(int branchId) async {
    loadingBranchDepts.value = true;
    try {
      departments.assignAll(await _api.getEffectiveDepartments(branchId));
    } catch (_) {
      departments.clear();
    } finally {
      loadingBranchDepts.value = false;
    }
  }

  // Filter branches by the selected client company
  List<Branch> get filteredBranches {
    final cid = selectedClientId.value;
    if (cid == null) return const [];
    return branches.where((b) => b.clientCompanyId == cid).toList();
  }

  // Global designations + those scoped to selected client
  List<Designation> get filteredDesignations {
    final cid = selectedClientId.value;
    return designations
        .where((d) => d.clientCompanyId == null || d.clientCompanyId == cid)
        .toList();
  }

  // ── Lookup helpers (avoid package:collection dependency) ──────────────────
  String _lookupClientName(int? id) {
    if (id == null) return '';
    for (final c in clients) {
      if (c.id == id) return c.clientName;
    }
    return '';
  }

  String _lookupBranchName(int? id) {
    if (id == null) return '';
    for (final b in branches) {
      if (b.id == id) return b.branchName;
    }
    return '';
  }

  String _lookupDepartmentName(int? id) {
    if (id == null) return '';
    for (final d in departments) {
      if (d.id == id) return d.departmentName;
    }
    return '';
  }

  String _lookupDesignationName(int? id) {
    if (id == null) return '';
    for (final d in designations) {
      if (d.id == id) return d.designationName;
    }
    return '';
  }

  // Confirmation date disabled for now — uncomment to restore.
  // void markConfirmationTouched() => _confirmationTouched = true;

  void setDocument(String key, File file) => documents[key] = file;
  void setDocumentBytes(String key, List<int> bytes, String name) {
    documentBytes[key] = bytes;
    documentNames[key] = name;
  }

  void clearDocument(String key) {
    documents.remove(key);
    documentBytes.remove(key);
    documentNames.remove(key);
  }

  bool get aadhaarConsentMissing =>
      aadhaarController.text.length == 12 && !aadhaarConsentGiven.value;

  // A confirmed Aadhaar collision that must block creation. REHIRE / ARCHIVED
  // are informational (HR may still proceed), so they don't block here.
  bool get aadhaarBlocking =>
      aadhaarCheckState.value == 'ACTIVE_DUPLICATE' ||
      aadhaarCheckState.value == 'PENDING_DUPLICATE';

  /// Fixed-length fields that were started but never finished.
  ///
  /// The missing-field check only covers what the employment type makes
  /// MANDATORY, so without this an optional second mobile, UAN or ESIC could
  /// still reach the backend half-typed. Each is only judged once something
  /// has been entered — leaving an optional field blank stays fine.
  List<String> get incompleteNumbers {
    final out = <String>[];
    void check(String label, String value, int len) {
      final v = value.trim();
      if (v.isNotEmpty && v.length != len)
        out.add('$label must be $len digits');
    }

    check('Phone Number', phoneController.text, 10);
    check('Second Mobile', secondaryPhoneController.text, 10);
    check('UAN', uanController.text, 12);
    check('ESIC Number', esicController.text, 10);
    return out;
  }

  /// Family Members is mandatory: at least one member must be added.
  bool get familyMissing => familyMembers.isEmpty;

  /// The line shown in the missing-items panel while no member is added.
  static const familyMissingLabel = 'Family Members (add at least one)';

  bool get canSubmit =>
      !familyMissing &&
      missingFields.isEmpty &&
      missingDocs.isEmpty &&
      !aadhaarConsentMissing &&
      !aadhaarBlocking &&
      incompleteNumbers.isEmpty &&
      emailCheckState.value != 'TAKEN' &&
      phoneCheckState.value != 'TAKEN' &&
      !submitting.value;

  void recomputeMissing() {
    final type = employmentType.value;
    final hasClient = selectedClientId.value != null;

    final vals = <String, String>{
      'aadhaarNumber': aadhaarController.text,
      'fullName': fullNameController.text,
      'fatherHusbandName': fatherHusbandNameController.text,
      'motherName': motherNameController.text,
      'email': emailController.text,
      // A mobile number only counts once all 10 digits are in — same idea as
      // the date fields below. Without this a half-typed number cleared the
      // "missing" flag and the form could be submitted with 4 digits.
      'phone': phoneController.text.trim().length == 10
          ? phoneController.text.trim()
          : '',
      'secondaryPhone': secondaryPhoneController.text.trim().length == 10
          ? secondaryPhoneController.text.trim()
          : '',
      // A date only counts once fully typed as DD-MM-YYYY (10 chars).
      'dateOfBirth': dobController.text.length == 10 ? dobController.text : '',
      'gender': genderValue.value,
      'maritalStatus': maritalStatusValue.value,
      'bloodGroup': bloodGroupController.text,
      'caste': casteController.text,
      'permanentAddress': permanentAddressController.text,
      'currentAddress': currentAddressController.text,
      'joiningDate': joiningDateController.text.length == 10
          ? joiningDateController.text
          : '',
      'clientCompanyId': selectedClientId.value?.toString() ?? '',
      'branchId': selectedBranchId.value?.toString() ?? '',
      'departmentId': selectedDepartmentId.value?.toString() ?? '',
      'designationId': selectedDesignationId.value?.toString() ?? '',
      'bankName': bankNameValue.value,
      'bankAccountNumber': bankAccountController.text,
      'ifscCode': ifscController.text,
      'pan': panController.text,
    };

    missingFields.value = requiredFieldKeys(type, hasClient: hasClient)
        .where((k) =>
            k != 'familyDetails' &&
            k != 'departmentId' && // Department is optional
            (vals[k] ?? '').trim().isEmpty)
        .toList();

    final reqDocs = <String>{...requiredDocKeys(type)};
    if (panController.text.trim().isNotEmpty) reqDocs.add('PAN_CARD');
    missingDocs.value = reqDocs
        .where((d) => d == 'PHOTO'
            ? profilePicture.value == null
            : !documents.containsKey(d))
        .toList();
  }

  Future<void> submit() async {
    recomputeMissing();
    if (familyMissing) {
      expandedSections.add(6); // open Family Members
      Get.snackbar('Family Members required',
          'Add at least one family member before creating the employee.',
          backgroundColor: AppColors.warning,
          colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM,
          margin: const EdgeInsets.all(16));
      return;
    }
    if (!canSubmit) return;
    submitting.value = true;
    stepResults.clear();
    createdEmployeeId.value = null;

    // The previous attempt ended (finished, discarded or cleared) → this save
    // is a new attempt with a new key. Otherwise the SAME key is kept, so a
    // retry replaces this form's own unfinished draft.
    if (_attemptEnded) {
      _attemptKey = _newAttemptKey();
      _attemptEnded = false;
      _saveDraftNow();
    }

    final fullName = fullNameController.text.trim();
    final nameParts =
        fullName.split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList();
    final firstName = nameParts.isNotEmpty ? nameParts.first : fullName;
    final lastName = nameParts.length > 1 ? nameParts.sublist(1).join(' ') : '';

    // ── Step 1: Check Aadhaar availability ────────────────────────────────
    if (aadhaarController.text.trim().length == 12) {
      _setStep('aadhaar_check', 'Check Aadhaar', 'RUNNING');
      try {
        await _api.checkAadhaar(aadhaarController.text.trim(),
            creationAttemptKey: _attemptKey);
        _setStep('aadhaar_check', 'Check Aadhaar', 'SUCCESS');
      } catch (e) {
        _setStep('aadhaar_check', 'Check Aadhaar', 'FAILED', error: _errMsg(e));
        submitting.value = false;
        return;
      }
    }

    // ── Step 2: Check phone availability ──────────────────────────────────
    if (phoneController.text.trim().isNotEmpty) {
      _setStep('phone_check', 'Check phone', 'RUNNING');
      try {
        await _api.checkAvailability({
          'phone': phoneController.text.trim(),
          'creationAttemptKey': _attemptKey,
        });
        _setStep('phone_check', 'Check phone', 'SUCCESS');
      } catch (e) {
        _setStep('phone_check', 'Check phone', 'FAILED', error: _errMsg(e));
        submitting.value = false;
        return;
      }
    }

    // ── Step 3 (FATAL): Create core employee record ──────────────────────
    _setStep('core', 'Create employee record', 'RUNNING');
    int? newId;
    try {
      // Convert DD-MM-YYYY display values back to YYYY-MM-DD for the API
      final dobApi = _toApi(dobController.text.trim());
      final joiningApi = _toApi(joiningDateController.text.trim());
      final confirmApi = _toApi(confirmationDateController.text.trim());

      final payload = {
        'firstName': firstName,
        'lastName': lastName,
        'customCode': null,
        'email': emailController.text.trim().isNotEmpty
            ? emailController.text.trim()
            : null,
        'phone': phoneController.text.trim().isNotEmpty
            ? phoneController.text.trim()
            : null,
        'dateOfBirth': dobApi.isNotEmpty ? dobApi : null,
        'gender': genderValue.value.isNotEmpty ? genderValue.value : null,
        'bloodGroup': bloodGroupController.text.trim().isNotEmpty
            ? bloodGroupController.text.trim()
            : null,
        'maritalStatus': maritalStatusValue.value.isNotEmpty
            ? maritalStatusValue.value
            : null,
        'fatherHusbandName': fatherHusbandNameController.text.trim().isNotEmpty
            ? fatherHusbandNameController.text.trim()
            : null,
        'motherName': motherNameController.text.trim().isNotEmpty
            ? motherNameController.text.trim()
            : null,
        'secondaryPhone': secondaryPhoneController.text.trim().isNotEmpty
            ? secondaryPhoneController.text.trim()
            : null,
        'caste': casteController.text.trim().isNotEmpty
            ? casteController.text.trim()
            : null,
        'permanentAddress': permanentAddressController.text.trim().isNotEmpty
            ? permanentAddressController.text.trim()
            : null,
        'currentAddress': currentAddressController.text.trim().isNotEmpty
            ? currentAddressController.text.trim()
            : null,
        'employmentType': employmentType.value,
        'joiningDate': joiningApi.isNotEmpty ? joiningApi : null,
        'confirmationDate': confirmApi.isNotEmpty ? confirmApi : null,
        'designationId': selectedDesignationId.value,
        if (selectedClientId.value != null)
          'placement': {
            'clientCompanyId': selectedClientId.value,
            'branchId': selectedBranchId.value,
            'departmentId': selectedDepartmentId.value,
            'startDate': joiningApi.isNotEmpty ? joiningApi : null,
          },
        'pan': panController.text.trim().isNotEmpty
            ? panController.text.trim()
            : null,
        'uan': uanController.text.trim().isNotEmpty
            ? uanController.text.trim()
            : null,
        'aadhaarNumber': aadhaarController.text.trim().isNotEmpty
            ? aadhaarController.text.trim()
            : null,
        'aadhaarConsentGiven': aadhaarController.text.trim().length == 12
            ? aadhaarConsentGiven.value
            : null,
        'aadhaarLast4': null,
        'previousEmployeeId': null,
        'pfAccountNumber': pfController.text.trim().isNotEmpty
            ? pfController.text.trim()
            : null,
        'esicNumber': esicController.text.trim().isNotEmpty
            ? esicController.text.trim()
            : null,
        'initialRole': null,
        // Same key for every retry of this save (BRD §4.1).
        'creationAttemptKey': _attemptKey,
      };
      final res = await _api.createEmployee(payload);
      newId = res['data']?['employeeId'] ?? res['data']?['id'];
      createdEmployeeId.value = newId;
      createdEmployee.value = {
        'firstName': firstName,
        'lastName': lastName,
        'employeeCode': res['data']?['employeeCode'],
        'email': payload['email'],
        'phone': payload['phone'],
        'status': res['data']?['status'],
      };
      _setStep('core', 'Create employee record', 'SUCCESS');
      // Saved, not finished yet — Cancel is possible until finish succeeds.
      // (A retry's 201 carries a NEW employeeId; newId above is always the
      // one from this answer, used for every later step.)
      unfinishedDraftId.value = newId;
    } catch (e) {
      _setStep('core', 'Create employee record', 'FAILED', error: _errMsg(e));
      submitting.value = false;
      _handleSaveFailure(e);
      return; // fatal
    }

    if (newId == null) {
      submitting.value = false;
      return;
    }

    // ── Step 4: Bank account ─────────────────────────────────────────────
    if (bankAccountController.text.trim().isNotEmpty) {
      _setStep('bank', 'Add bank account', 'RUNNING');
      try {
        final branch = bankBranchController.text.trim();
        await _api.addBankAccount(newId, {
          'accountHolderName': fullName,
          'accountNumber': bankAccountController.text.trim(),
          'bankName': bankNameValue.value,
          'ifscCode': ifscController.text.trim().toUpperCase(),
          // Auto-filled from the IFSC lookup; omitted when it stayed empty so
          // we never send a null the DTO may reject.
          if (branch.isNotEmpty) 'branchName': branch,
          'accountType': 'SAVINGS',
          'isPrimary': true,
        });
        _setStep('bank', 'Add bank account', 'SUCCESS');
      } catch (e) {
        _setStep('bank', 'Add bank account', 'FAILED', error: _errMsg(e));
        if (_draftGone(e)) return _onDraftCleared();
      }
    }

    // ── Step 5: Profile photo ────────────────────────────────────────────
    if (profilePictureBytes.value != null &&
        profilePictureBytes.value!.isNotEmpty) {
      _setStep('photo', 'Upload profile photo', 'RUNNING');
      try {
        final formData = FormData.fromMap({
          'photo': MultipartFile.fromBytes(
            profilePictureBytes.value!,
            filename: profilePictureName.value.isNotEmpty
                ? profilePictureName.value
                : 'photo.jpg',
          ),
        });
        await ApiClient.instance.post(
          '/api/v1/employees/$newId/photo',
          data: formData,
        );
        _setStep('photo', 'Upload profile photo', 'SUCCESS');
      } catch (e) {
        _setStep('photo', 'Upload profile photo', 'FAILED', error: _errMsg(e));
        if (_draftGone(e)) return _onDraftCleared();
      }
    } else if (profilePicture.value != null) {
      // Fallback: try File.readAsBytes (works on mobile, may fail on web)
      _setStep('photo', 'Upload profile photo', 'RUNNING');
      try {
        await _api.uploadProfilePicture(newId, profilePicture.value!);
        _setStep('photo', 'Upload profile photo', 'SUCCESS');
      } catch (e) {
        _setStep('photo', 'Upload profile photo', 'FAILED', error: _errMsg(e));
        if (_draftGone(e)) return _onDraftCleared();
      }
    }

    // ── Step 6: Documents (use stored bytes for web compat) ────────────
    final allDocKeys = <String>{...documents.keys, ...documentBytes.keys};
    final failedDocs = <String>[]; // for the sent-for-approval warning (§7)
    for (final key in allDocKeys) {
      final stepKey = 'doc_$key';
      _setStep(stepKey, 'Upload $key', 'RUNNING');
      try {
        String docCategory = 'IDENTITY';
        if (key == 'BANK_PROOF') docCategory = 'FINANCIAL';

        final bytes = documentBytes[key];
        final name = documentNames[key] ?? 'document.jpg';

        if (bytes != null && bytes.isNotEmpty) {
          // Use stored bytes (works on web and mobile)
          final formData = FormData.fromMap({
            'file': MultipartFile.fromBytes(bytes, filename: name),
            'employeeId': newId.toString(),
            'documentCategory': docCategory,
            'documentType': key,
            'replaceExisting': 'true',
          });
          await ApiClient.instance
              .post('/api/v1/documents/upload', data: formData);
        } else if (documents.containsKey(key)) {
          // Fallback: use File (mobile only)
          await _api.uploadDocument(
            employeeId: newId,
            documentCategory: docCategory,
            documentType: key,
            file: documents[key]!,
          );
        }
        _setStep(stepKey, 'Upload $key', 'SUCCESS');
      } catch (e) {
        _setStep(stepKey, 'Upload $key', 'FAILED', error: _errMsg(e));
        if (_draftGone(e)) return _onDraftCleared();
        failedDocs.add(key);
      }
    }

    // ── Step 7: Emergency contacts ───────────────────────────────────────
    var contactsNotSaved = 0; // for the sent-for-approval warning (§7)
    if (emergencyContacts.isNotEmpty) {
      _setStep('emergency',
          'Add ${emergencyContacts.length} emergency contact(s)', 'RUNNING');
      var saved = 0;
      try {
        for (final contact in emergencyContacts) {
          await _api.addEmergencyContact(newId, contact);
          saved++;
        }
        _setStep('emergency', 'Add emergency contacts', 'SUCCESS');
      } catch (e) {
        _setStep('emergency', 'Add emergency contacts', 'FAILED',
            error: _errMsg(e));
        if (_draftGone(e)) return _onDraftCleared();
        contactsNotSaved = emergencyContacts.length - saved;
      }
    }

    // ── Step 8: Family members ───────────────────────────────────────────
    var familyNotSaved = 0; // for the sent-for-approval warning (§7)
    if (familyMembers.isNotEmpty) {
      _setStep(
          'family', 'Add ${familyMembers.length} family member(s)', 'RUNNING');
      var saved = 0;
      try {
        for (final member in familyMembers) {
          await _api.addFamilyMember(newId, member);
          saved++;
        }
        _setStep('family', 'Add family members', 'SUCCESS');
      } catch (e) {
        _setStep('family', 'Add family members', 'FAILED', error: _errMsg(e));
        if (_draftGone(e)) return _onDraftCleared();
        familyNotSaved = familyMembers.length - saved;
      }
    }

    // ── Step 9: Finalize (always attempt — backend validates) ──────────
    _setStep('finalize', 'Finalize employee creation', 'RUNNING');
    var finalized = false;
    try {
      // Repeated by itself on no answer / 5xx (1 s, then 3 s) — finish is
      // safe to repeat and never makes anything twice.
      final finRes = await _api.finalizeEmployeeCreationWithRetry(newId);
      final fd = _asMapOrNull(finRes['data']) ?? const <String, dynamic>{};
      createdEmployee.value = {
        ...?createdEmployee.value,
        'employeeCode': finRes['data']?['employeeCode'] ??
            createdEmployee.value?['employeeCode'],
        'tempPassword': finRes['data']?['tempPassword'],
        'status': finRes['data']?['status'] ?? createdEmployee.value?['status'],
        // New fields — optional: an older server sends neither, and then
        // nothing extra is shown (key absent ≠ key present with null).
        'loginSetupKnown': fd.containsKey('loginSetup'),
        'loginSetup': fd['loginSetup'],
        'roleAssigned': fd['roleAssigned'],
        'finalizeMessage': finRes['message'],
      };
      _setStep('finalize', 'Finalize employee creation', 'SUCCESS');
      finalized = true;
      // The attempt has ended; the next save starts a new one (new key then).
      _attemptEnded = true;
      unfinishedDraftId.value = null;
    } catch (e) {
      _setStep('finalize', 'Finalize employee creation', 'FAILED',
          error: _errMsg(e));
      if (_draftGone(e)) return _onDraftCleared();
    }

    submitting.value = false;

    // Employee created — the saved draft is no longer needed, so clear it so a
    // fresh Add Employee form starts blank next time.
    // Only once FINISH succeeded: a saved-but-unfinished hire keeps the form
    // AND its attempt key on the phone, so saving again still replaces that
    // same draft on the server (BRD §4.1 §1).
    if (createdEmployeeId.value != null && finalized) {
      _draftDebounce?.cancel();
      try {
        await _storage.delete(key: _draftKey);
      } catch (_) {}
    }

    // A hire sent for approval whose OPTIONAL items failed (a family member,
    // an emergency contact, an extra document) must not leave silently: warn
    // and stay on this page (BRD §4.1 §7).
    if (finalized) {
      final sentForApproval =
          createdEmployee.value?['loginSetup'] == 'AT_APPROVAL' ||
              (createdEmployee.value?['status'] ?? '').toString() ==
                  'PENDING_APPROVAL';
      final requiredDocs = requiredDocKeys(employmentType.value).toSet();
      final extraDocsFailed =
          failedDocs.where((k) => !requiredDocs.contains(k)).toList();
      final notSaved = <String>[
        if (familyNotSaved > 0)
          '$familyNotSaved family member${familyNotSaved == 1 ? '' : 's'}',
        if (contactsNotSaved > 0)
          '$contactsNotSaved emergency contact${contactsNotSaved == 1 ? '' : 's'}',
        ...extraDocsFailed.map((k) => 'document $k'),
      ];
      if (sentForApproval && notSaved.isNotEmpty) {
        _refreshDashboardAndList();
        _showSentWithGaps(notSaved, newId);
        return;
      }
    }

    // The employee record exists now — refresh the Dashboard and Employees
    // tabs, and switch to Employees behind the result sheet, so tapping
    // Done lands on the updated list.
    _refreshDashboardAndList();
    TabSwitcher.switchTo(1); // 1 = Employees tab in MainShell

    _showSuccess();
  }

  /// Re-fetch Dashboard summary and the Employees list (same calls those
  /// pages already make on load). Guards keep this safe if either isn't
  /// registered yet.
  void _refreshDashboardAndList() {
    if (Get.isRegistered<DashboardController>()) {
      Get.find<DashboardController>().load();
    }
    if (Get.isRegistered<EmployeeController>()) {
      Get.find<EmployeeController>().fetchEmployees();
    }
  }

  void _setStep(String key, String label, String status, {String? error}) {
    stepResults[key] = {
      'label': label,
      'status': status,
      if (error != null) 'error': error
    };
  }

  String _errMsg(dynamic e) {
    if (e is DioException) return ApiFailure.fromDioException(e).message;
    return e.toString();
  }

  void _showSuccess() {
    Get.bottomSheet(
      isDismissible: false,
      // isScrollControlled lets the sheet grow past the default ~half-screen
      // so its own scroll view can manage height instead of overflowing.
      isScrollControlled: true,
      _SuccessSheet(
        name: fullNameController.text.trim(),
        employeeCode: createdEmployee.value?['employeeCode'] ?? '',
        tempPassword: createdEmployee.value?['tempPassword'],
        stepResults: Map.from(stepResults),
        loginSetupKnown: createdEmployee.value?['loginSetupKnown'] == true,
        loginSetup: createdEmployee.value?['loginSetup']?.toString(),
        roleAssigned: createdEmployee.value?['roleAssigned'] is bool
            ? createdEmployee.value!['roleAssigned'] as bool
            : null,
        finalizeMessage: createdEmployee.value?['finalizeMessage']?.toString(),
      ),
    );
  }

  // ═════════════════════════════════════════════════════════════════════════
  // RECOVERY AFTER A FAILED SAVE (BRD §4.1, ADR-082)
  // ═════════════════════════════════════════════════════════════════════════

  /// 404 / 403 for the draft's id on a step after the save = the draft was
  /// cleared (15 minutes without activity).
  bool _draftGone(Object e) {
    if (e is! DioException) return false;
    final code = e.response?.statusCode;
    return code == 404 || code == 403;
  }

  /// Stop the remaining steps and send the user back to Save, which will run
  /// as a NEW attempt (new key) and redo every step.
  Future<void> _onDraftCleared() async {
    submitting.value = false;
    unfinishedDraftId.value = null;
    createdEmployeeId.value = null;
    _attemptEnded = true;
    _showNotice(
      title: 'Attempt cleared',
      message: 'This attempt was cleared after 15 minutes without activity '
          '— Save again.',
      color: AppColors.warning,
    );
  }

  /// The save's answers (§2), and every other failure of the save shown with
  /// the server's own message — e.g. {"status":"ERROR","message":"Missing
  /// required information for employment type CONTRACT: Designation"}.
  void _handleSaveFailure(Object e) {
    if (e is! DioException) {
      _showSaveError(e.toString());
      return;
    }
    if (e.type == DioExceptionType.cancel) return;
    if (e.response == null) {
      // Keep the form AND the key — pressing Create again replaces this
      // attempt's draft if the first save did land.
      _showNotice(
        title: 'No answer',
        message: 'The save got no answer. Check the connection and press '
            'Create Employee again — nothing is saved twice.',
        color: AppColors.warning,
      );
      return;
    }
    final body = e.response?.data;
    final data = body is Map ? _asMapOrNull(body['data']) : null;
    final msg = body is Map ? body['message']?.toString() : null;
    if (e.response?.statusCode == 409) {
      final already = _asMapOrNull(data?['alreadyCreated']);
      if (already != null) {
        // This form's earlier attempt finished but its reply was lost.
        _attemptEnded = true;
        unfinishedDraftId.value = null;
        _showAlreadyCreated(already);
        return;
      }
      final ua = _asMapOrNull(data?['unfinishedAttempt']);
      if (ua != null) {
        _showUnfinishedAttempt(ua, msg, fromSave: true);
        return;
      }
    }
    // Anything else (400 validation, 409 duplicate of a finished employee,
    // 403, 5xx…): the server's message, falling back to the app's usual text.
    _showSaveError((msg != null && msg.trim().isNotEmpty) ? msg : _errMsg(e));
  }

  void _showSaveError(String message) {
    _showNotice(
      title: 'Employee not created',
      message: message,
      color: AppColors.danger,
    );
  }

  /// "You started adding this person…" / "RAVI SHARMA started adding…".
  void _showUnfinishedAttempt(Map<String, dynamic> ua, String? serverMessage,
      {required bool fromSave}) {
    final id = ua['employeeId'] is int
        ? ua['employeeId'] as int
        : int.tryParse(ua['employeeId']?.toString() ?? '');
    final mine = ua['mine'] == true;
    final canDiscard = mine || ua['canDiscard'] == true;
    final text = (serverMessage != null && serverMessage.trim().isNotEmpty)
        ? serverMessage
        : unfinishedAttemptText(ua);
    _showNotice(
      title: 'Unfinished attempt',
      message: text,
      color: AppColors.warning,
      action: (id != null && canDiscard)
          ? (mine && fromSave ? 'Discard it and save again' : 'Discard it')
          : null,
      onAction: id == null
          ? null
          : () async {
              final ok = await discardAttempt(id);
              if (!ok) return;
              if (mine && fromSave) {
                submit(); // save again
              } else {
                _recheckLive();
              }
            },
    );
  }

  /// "This employee was already created." — opens it.
  void _showAlreadyCreated(Map<String, dynamic> ac) {
    final id = ac['employeeId'] is int
        ? ac['employeeId'] as int
        : int.tryParse(ac['employeeId']?.toString() ?? '');
    final awaiting = ac['awaitingApproval'] == true;
    _showNotice(
      title: 'Already created',
      message: 'This employee was already created.'
          '${awaiting ? ' It is waiting for approval.' : ''}',
      color: AppColors.info,
      action: id == null ? null : 'Open employee',
      onAction: id == null
          ? null
          : () async {
              _refreshDashboardAndList();
              Get.to(() => EmployeeEditPage(employeeId: id),
                  transition: Transition.cupertino);
            },
    );
  }

  /// Discard an unfinished draft (§6). Handles every answer and returns true
  /// only when the server confirmed the discard.
  Future<bool> discardAttempt(int id) async {
    if (discarding.value) return false;
    discarding.value = true;
    try {
      await _api.discardEmployeeCreation(id);
      if (unfinishedDraftId.value == id) {
        // It was THIS form's attempt → it has ended; next save = new key.
        unfinishedDraftId.value = null;
        createdEmployeeId.value = null;
        _attemptEnded = true;
      }
      Get.snackbar(
          'Cancelled', 'Employee creation cancelled — nothing was saved.',
          backgroundColor: AppColors.success,
          colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM,
          margin: const EdgeInsets.all(16));
      return true;
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      final body = e.response?.data;
      final data = body is Map ? _asMapOrNull(body['data']) : null;
      final already = _asMapOrNull(data?['alreadyCreated']);
      if (code == 409 && already != null) {
        // Never "cancelled" — it was finished.
        if (unfinishedDraftId.value == id) {
          unfinishedDraftId.value = null;
          _attemptEnded = true;
        }
        _showAlreadyCreated(already);
      } else if (code == 403) {
        _showNotice(
          title: 'Not allowed',
          message: 'Only the person who started adding this employee, or a '
              'Tenant Admin, can discard it.',
          color: AppColors.danger,
        );
      } else if (e.response == null) {
        _showNotice(
          title: 'No answer',
          message: 'The cancel got no answer. If the employee was saved they '
              'are in the list; an unfinished attempt clears by itself in '
              'about 20 minutes.',
          color: AppColors.warning,
        );
      } else {
        _showNotice(
            title: 'Could not cancel',
            message: _errMsg(e),
            color: AppColors.danger);
      }
      return false;
    } finally {
      discarding.value = false;
    }
  }

  /// Cancel this form's saved-but-unfinished hire (the footer bar).
  Future<void> cancelUnfinished() async {
    final id = unfinishedDraftId.value;
    if (id == null) return;
    final ok = await Get.dialog<bool>(AlertDialog(
      title: const Text('Cancel this hire?'),
      content: const Text(
          'The hire was saved but not finished. Cancelling removes it — '
          'the form stays filled in, so you can save again.'),
      actions: [
        TextButton(
            onPressed: () => Get.back(result: false),
            child: const Text('Keep')),
        TextButton(
            onPressed: () => Get.back(result: true),
            child: const Text('Cancel hire',
                style: TextStyle(color: AppColors.danger))),
      ],
    ));
    if (ok == true) await discardAttempt(id);
  }

  /// Discard from a live-check notice, then check the fields again.
  Future<void> discardFromCheck(Map<String, dynamic> ua) async {
    final id = ua['employeeId'] is int
        ? ua['employeeId'] as int
        : int.tryParse(ua['employeeId']?.toString() ?? '');
    if (id == null) return;
    if (await discardAttempt(id)) _recheckLive();
  }

  void _recheckLive() {
    _onAadhaarChanged();
    _onEmailChanged();
    _onPhoneChanged();
  }

  /// §7 — sent for approval, but optional items were not saved. Stays here.
  void _showSentWithGaps(List<String> notSaved, int id) {
    _showNotice(
      title: 'Sent for approval',
      message: 'Sent for approval, but these were not saved: '
          '${notSaved.join(', ')} — add them from the hire\'s page before it '
          'is approved.',
      color: AppColors.warning,
      action: "Open the hire's page",
      onAction: () async => Get.to(() => EmployeeEditPage(employeeId: id),
          transition: Transition.cupertino),
    );
  }

  void _showNotice({
    required String title,
    required String message,
    required Color color,
    String? action,
    Future<void> Function()? onAction,
  }) {
    Get.dialog(AlertDialog(
      title: Row(children: [
        Icon(Icons.info_outline_rounded, color: color, size: 20),
        const SizedBox(width: 8),
        Expanded(child: Text(title)),
      ]),
      content: Text(message),
      actions: [
        TextButton(onPressed: () => Get.back(), child: const Text('OK')),
        if (action != null && onAction != null)
          TextButton(
            onPressed: () {
              Get.back();
              onAction();
            },
            child: Text(action, style: TextStyle(color: color)),
          ),
      ],
    ));
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// PAGE
// ═══════════════════════════════════════════════════════════════════════════════
class AddEmployeePage extends StatelessWidget {
  const AddEmployeePage({super.key});

  @override
  Widget build(BuildContext context) {
    // Put controller here — single instance for this page
    final ctrl = Get.put(AddEmployeeController());
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: _buildAppBar(context, ctrl),
      body: _buildBody(ctrl),
      bottomNavigationBar: _buildFooter(context, ctrl),
    );
  }

  /// Leave Add Employee and land on the Dashboard.
  ///
  /// Inside MainShell this page is a tab of an IndexedStack, not a pushed
  /// route, so Get.back() has nothing to pop and silently does nothing.
  /// In that case switch the shell to tab 0 (Dashboard). If this page is
  /// ever opened as its own route instead, pop it as before.
  void _goToDashboard(BuildContext context) {
    FocusScope.of(context).unfocus(); // close the keyboard first
    final insideShell =
        context.findAncestorWidgetOfExactType<IndexedStack>() != null;
    if (!insideShell && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
      return;
    }
    TabSwitcher.switchTo(0); // 0 = Dashboard tab in MainShell
  }

  PreferredSizeWidget _buildAppBar(
      BuildContext context, AddEmployeeController ctrl) {
    return AppBar(
      backgroundColor: AppColors.surface,
      elevation: 0,
      scrolledUnderElevation: 1,
      shadowColor: AppColors.border,
      leading: IconButton(
        icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
        onPressed: () => _goToDashboard(context),
      ),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Add Employee', style: AppTextStyles.headingMedium),
          Text('New hire onboarding',
              style: AppTextStyles.caption
                  .copyWith(color: AppColors.textTertiary)),
        ],
      ),
      titleSpacing: 0,
      actions: [
        Obx(() {
          final n = ctrl.missingFields.length +
              ctrl.missingDocs.length +
              (ctrl.familyMissing ? 1 : 0);
          if (n == 0) return const SizedBox.shrink();
          return Center(
            child: Container(
              margin: const EdgeInsets.only(right: 16),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.warningLight,
                borderRadius: BorderRadius.circular(AppRadius.full),
              ),
              child: Text('$n missing',
                  style: AppTextStyles.caption.copyWith(
                      color: AppColors.warning, fontWeight: FontWeight.w600)),
            ),
          );
        }),
        // Manually clear the whole form (and the saved draft).
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: TextButton.icon(
            onPressed: () => _confirmReset(context, ctrl),
            icon: const Icon(Icons.restart_alt_rounded,
                size: 18, color: AppColors.danger),
            label: Text('Reset',
                style: AppTextStyles.caption.copyWith(
                    color: AppColors.danger, fontWeight: FontWeight.w600)),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 36),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
        ),
      ],
    );
  }

  /// Asks for confirmation before wiping the form, then resets it.
  void _confirmReset(BuildContext context, AddEmployeeController ctrl) {
    Get.dialog(
      AlertDialog(
        title: const Text('Reset form?'),
        content: const Text(
            'This clears everything you have entered, including the saved '
            'draft. This cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Get.back(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              Get.back();
              ctrl.resetForm();
            },
            child:
                const Text('Reset', style: TextStyle(color: AppColors.danger)),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(AddEmployeeController ctrl) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Form(
        key: ctrl.formKey,
        child: Column(children: [
          _ProgressStrip(ctrl: ctrl),
          const SizedBox(height: 16),
          _PhotoHeader(ctrl: ctrl),
          const SizedBox(height: 16),
          _AccordionSection(
              index: 0,
              ctrl: ctrl,
              title: 'Employment Type',
              subtitle: 'Determines required fields and documents',
              accentColor: AppColors.accent,
              child: _EmploymentTypeSection(ctrl: ctrl)),
          const SizedBox(height: 10),
          _AccordionSection(
              index: 1,
              ctrl: ctrl,
              title: 'Identity',
              subtitle: 'Aadhaar — stored encrypted, only last 4 shown',
              accentColor: AppColors.info,
              child: _IdentitySection(ctrl: ctrl)),
          const SizedBox(height: 10),
          _AccordionSection(
              index: 2,
              ctrl: ctrl,
              title: 'Personal Info',
              subtitle: 'Name, contact, date of birth',
              child: _PersonalInfoSection(ctrl: ctrl)),
          const SizedBox(height: 10),
          _AccordionSection(
              index: 3,
              ctrl: ctrl,
              title: 'Job Details',
              subtitle: 'Joining date, placement, designation',
              accentColor: AppColors.success,
              child: _JobDetailsSection(ctrl: ctrl)),
          const SizedBox(height: 10),
          _AccordionSection(
              index: 4,
              ctrl: ctrl,
              title: 'Bank & Tax',
              subtitle: 'Account, PAN, UAN, PF, ESIC',
              accentColor: AppColors.warning,
              child: _BankTaxSection(ctrl: ctrl)),
          const SizedBox(height: 10),
          _AccordionSection(
              index: 5,
              ctrl: ctrl,
              title: 'Documents',
              subtitle: 'Aadhaar, PAN, bank proof and more',
              accentColor: AppColors.info,
              child: _DocumentsSection(ctrl: ctrl)),
          const SizedBox(height: 10),
          _AccordionSection(
              index: 6,
              ctrl: ctrl,
              title: 'Family Members',
              subtitle: 'Required — add at least one family member',
              accentColor: const Color(0xFF7C3AED),
              child: _FamilyMembersSection(ctrl: ctrl)),
          const SizedBox(height: 10),
          _AccordionSection(
              index: 7,
              ctrl: ctrl,
              title: 'Emergency Contacts',
              subtitle: 'Non-family emergency contacts',
              accentColor: AppColors.danger,
              child: _EmergencyContactsSection(ctrl: ctrl)),
          const SizedBox(height: 16),
          _MissingPanel(ctrl: ctrl),
          const SizedBox(height: 120),
        ]),
      ),
    );
  }

  Widget _buildFooter(BuildContext context, AddEmployeeController ctrl) {
    return Container(
      padding: EdgeInsets.fromLTRB(
          16, 12, 16, 12 + MediaQuery.of(context).padding.bottom),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        // A hire saved on the server but not finished (finish failed or got
        // no answer) can be cancelled from here (BRD §4.1 §6).
        Obx(() {
          if (ctrl.unfinishedDraftId.value == null || ctrl.submitting.value) {
            return const SizedBox.shrink();
          }
          return Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
            decoration: BoxDecoration(
              color: AppColors.warningLight,
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Row(children: [
              const Icon(Icons.hourglass_top_rounded,
                  size: 16, color: AppColors.warning),
              const SizedBox(width: 8),
              Expanded(
                child: Text('Saved but not finished',
                    style: AppTextStyles.caption.copyWith(
                        color: AppColors.warning, fontWeight: FontWeight.w600)),
              ),
              TextButton(
                onPressed: ctrl.discarding.value ? null : ctrl.cancelUnfinished,
                child: Text(
                    ctrl.discarding.value ? 'Cancelling…' : 'Cancel this hire',
                    style: AppTextStyles.caption.copyWith(
                        color: AppColors.danger, fontWeight: FontWeight.w600)),
              ),
            ]),
          );
        }),
        Row(children: [
          AppButton(
              label: 'Cancel',
              variant: AppButtonVariant.ghost,
              onPressed: () => _goToDashboard(context)),
          const SizedBox(width: 10),
          Expanded(
            child: Obx(() => AppButton(
                  label:
                      ctrl.submitting.value ? 'Creating…' : 'Create Employee',
                  loading: ctrl.submitting.value,
                  onPressed: ctrl.canSubmit ? ctrl.submit : null,
                  fullWidth: true,
                )),
          ),
        ]),
      ]),
    );
  }
}

// ── Unfinished-attempt notice (live checks, BRD §4.1 §3) ─────────────────────
class _UnfinishedAttemptNotice extends StatelessWidget {
  final AddEmployeeController ctrl;
  final Map<String, dynamic> attempt;
  const _UnfinishedAttemptNotice({required this.ctrl, required this.attempt});

  @override
  Widget build(BuildContext context) {
    final canDiscard = attempt['mine'] == true || attempt['canDiscard'] == true;
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
      decoration: BoxDecoration(
        color: AppColors.warningLight,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Row(children: [
        Expanded(
          child: Text(unfinishedAttemptText(attempt),
              style:
                  AppTextStyles.caption.copyWith(color: AppColors.textPrimary)),
        ),
        if (canDiscard)
          Obx(() => TextButton(
                onPressed: ctrl.discarding.value
                    ? null
                    : () => ctrl.discardFromCheck(attempt),
                child: Text('Discard it',
                    style: AppTextStyles.caption.copyWith(
                        color: AppColors.danger, fontWeight: FontWeight.w600)),
              )),
      ]),
    );
  }
}

// ── Accordion wrapper — reads expandedSections once per card ──────────────────
class _AccordionSection extends StatelessWidget {
  final int index;
  final AddEmployeeController ctrl;
  final String title;
  final String subtitle;
  final Color? accentColor;
  final Widget child;

  const _AccordionSection({
    required this.index,
    required this.ctrl,
    required this.title,
    required this.subtitle,
    this.accentColor,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    // Each accordion independently observes expandedSections
    return Obx(() => SectionCard(
          title: title,
          subtitle: subtitle,
          isExpanded: ctrl.expandedSections.contains(index),
          onToggle: () => ctrl.toggleSection(index),
          accentColor: accentColor,
          child: child,
        ));
  }
}

// ── Missing fields panel — isolated Obx ──────────────────────────────────────
class _MissingPanel extends StatelessWidget {
  final AddEmployeeController ctrl;
  const _MissingPanel({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    return Obx(() => MissingFieldsPanel(
          // Half-typed fixed-length numbers are listed alongside the missing
          // ones, so a disabled Create button always says why.
          fields: [
            ...ctrl.missingFields.map(labelForField),
            ...ctrl.incompleteNumbers,
            if (ctrl.familyMissing) AddEmployeeController.familyMissingLabel,
          ],
          docs: ctrl.missingDocs.map(labelForDoc).toList(),
          consentMissing: ctrl.aadhaarConsentMissing,
          employmentTypeLabel: EmploymentType.values
              .firstWhere((e) => e.value == ctrl.employmentType.value,
                  orElse: () => EmploymentType.contract)
              .label,
        ));
  }
}

// ── Progress Strip ────────────────────────────────────────────────────────────
class _ProgressStrip extends StatelessWidget {
  final AddEmployeeController ctrl;
  const _ProgressStrip({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final missing = ctrl.missingFields.length +
          ctrl.missingDocs.length +
          (ctrl.aadhaarConsentMissing ? 1 : 0) +
          (ctrl.familyMissing ? 1 : 0);
      // +1 Aadhaar consent, +1 Family Members (mandatory)
      final total = fieldMatrix.length + docMatrix.length + 2;
      final done = (total - missing).clamp(0, total);
      final progress = done / total;
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text('$done of $total required fields done',
              style: AppTextStyles.caption),
          const Spacer(),
          Text('${(progress * 100).round()}%',
              style: AppTextStyles.caption.copyWith(
                  color: progress == 1.0 ? AppColors.success : AppColors.accent,
                  fontWeight: FontWeight.w600)),
        ]),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.full),
          child: LinearProgressIndicator(
            value: progress,
            minHeight: 5,
            backgroundColor: AppColors.surfaceVariant,
            valueColor: AlwaysStoppedAnimation<Color>(
                progress == 1.0 ? AppColors.success : AppColors.accent),
          ),
        ),
      ]);
    });
  }
}

// ── Photo Header ──────────────────────────────────────────────────────────────
class _PhotoHeader extends StatelessWidget {
  final AddEmployeeController ctrl;
  const _PhotoHeader({required this.ctrl});

  Future<void> _pick(BuildContext context) async {
    final src = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const _PickerSheet(title: 'Profile Photo'),
    );
    if (src == null) return;
    final img = await ImagePicker()
        .pickImage(source: src, maxWidth: 800, imageQuality: 85);
    if (img != null) {
      ctrl.profilePicture.value = File(img.path);
      ctrl.profilePictureBytes.value = await img.readAsBytes();
      ctrl.profilePictureName.value = img.name;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: AppColors.border),
        boxShadow: AppShadows.card,
      ),
      child: Row(children: [
        GestureDetector(
          onTap: () => _pick(context),
          child: Obx(() {
            final photo = ctrl.profilePicture.value;
            final bytes = ctrl.profilePictureBytes.value;
            // why: FileImage cannot read a picked file on Flutter Web (the
            // path is a blob URL) — the preview silently stayed blank. The
            // raw bytes are already captured at pick time for the upload, so
            // render from memory; File is only a mobile fallback.
            final ImageProvider? preview = bytes != null && bytes.isNotEmpty
                ? MemoryImage(Uint8List.fromList(bytes))
                : (photo != null ? FileImage(photo) as ImageProvider : null);
            return Stack(children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: AppColors.accentLight,
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                  border: Border.all(color: AppColors.accent.withOpacity(0.3)),
                  image: preview != null
                      ? DecorationImage(image: preview, fit: BoxFit.cover)
                      : null,
                ),
                child: preview == null
                    ? const Icon(Icons.person_rounded,
                        color: AppColors.accent, size: 32)
                    : null,
              ),
              Positioned(
                bottom: 0,
                right: 0,
                child: Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: AppColors.accent,
                    shape: BoxShape.circle,
                    border: Border.all(color: AppColors.surface, width: 2),
                  ),
                  child: const Icon(Icons.camera_alt_rounded,
                      color: Colors.white, size: 10),
                ),
              ),
            ]);
          }),
        ),
        const SizedBox(width: 14),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            // Read fullName reactively but DON'T put a text listener — use
            // a ValueListenableBuilder so we don't trigger the GetX scope error
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: ctrl.fullNameController,
              builder: (_, val, __) => Text(
                val.text.isEmpty ? 'New Employee' : val.text,
                style: AppTextStyles.headingSmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(height: 3),
            Obx(() {
              const map = {
                'CONTRACT': 'Contractual',
                'NAPS': 'NAPS',
                'FULL_TIME': 'Staff (Full Time)',
                'INTERN': 'Intern',
              };
              return Text(map[ctrl.employmentType.value] ?? '',
                  style: AppTextStyles.caption);
            }),
            const SizedBox(height: 4),
            GestureDetector(
              onTap: () => _pick(context),
              child: Text('Tap to add photo',
                  style: AppTextStyles.caption.copyWith(
                      color: AppColors.accent, fontWeight: FontWeight.w500)),
            ),
          ]),
        ),
        Obx(() => ctrl.profilePicture.value != null
            ? GestureDetector(
                onTap: () => ctrl.profilePicture.value = null,
                child: const Icon(Icons.close_rounded,
                    color: AppColors.textTertiary, size: 18),
              )
            : const SizedBox.shrink()),
      ]),
    );
  }
}

// ── Image source picker sheet ─────────────────────────────────────────────────
class _PickerSheet extends StatelessWidget {
  final String title;
  const _PickerSheet({required this.title});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 32),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.only(
            topLeft: Radius.circular(24), topRight: Radius.circular(24)),
      ),
      child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
                color: AppColors.border,
                borderRadius: BorderRadius.circular(100))),
        const SizedBox(height: 20),
        Text(title, style: AppTextStyles.headingMedium),
        const SizedBox(height: 16),
        _tile(context, Icons.camera_alt_rounded, 'Camera', ImageSource.camera),
        const SizedBox(height: 10),
        _tile(context, Icons.photo_library_rounded, 'Gallery',
            ImageSource.gallery),
        const SizedBox(height: 24),
      ])),
    );
  }

  Widget _tile(BuildContext ctx, IconData icon, String label, ImageSource src) {
    return GestureDetector(
      onTap: () => Navigator.pop(ctx, src),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.surfaceVariant,
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: Row(children: [
          Icon(icon, color: AppColors.accent),
          const SizedBox(width: 14),
          Text(label, style: AppTextStyles.bodyMedium),
        ]),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// SECTION CONTENT WIDGETS
// These are plain StatelessWidgets — they contain Obx only where needed,
// never nested inside another Obx at the call site.
// ═══════════════════════════════════════════════════════════════════════════════

class _EmploymentTypeSection extends StatelessWidget {
  final AddEmployeeController ctrl;
  const _EmploymentTypeSection({required this.ctrl});

  static const _types = [
    ('CONTRACT', 'Contractual', 'Default — flexible, minimal doc set'),
    ('NAPS', 'NAPS', 'Apprenticeship — full doc set required'),
    ('FULL_TIME', 'Staff (Full Time)', 'Full employee — all fields mandatory'),
    ('INTERN', 'Intern', 'Same requirements as NAPS'),
  ];

  @override
  Widget build(BuildContext context) {
    return Column(
      children: _types.map((t) {
        return Obx(() {
          final sel = ctrl.employmentType.value == t.$1;
          return GestureDetector(
            onTap: () => ctrl.employmentType.value = t.$1,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: sel ? AppColors.accentLight : AppColors.surface,
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(
                    color: sel ? AppColors.accent : AppColors.border,
                    width: sel ? 2 : 1),
              ),
              child: Row(children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: sel ? AppColors.accent : Colors.transparent,
                    border: Border.all(
                        color: sel ? AppColors.accent : AppColors.border,
                        width: 2),
                  ),
                  child: sel
                      ? const Icon(Icons.check_rounded,
                          color: Colors.white, size: 12)
                      : null,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(t.$2,
                          style: AppTextStyles.bodyMedium.copyWith(
                              fontWeight:
                                  sel ? FontWeight.w600 : FontWeight.w400,
                              color: sel
                                  ? AppColors.accent
                                  : AppColors.textPrimary)),
                      Text(t.$3, style: AppTextStyles.caption),
                    ],
                  ),
                ),
              ]),
            ),
          );
        });
      }).toList(),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
class _IdentitySection extends StatelessWidget {
  final AddEmployeeController ctrl;
  const _IdentitySection({required this.ctrl});

  Future<void> _pickDoc(BuildContext context, String key) async {
    final src = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const _PickerSheet(title: 'Upload Document'),
    );
    if (src == null) return;
    final img = await ImagePicker().pickImage(source: src, imageQuality: 90);
    if (img != null) {
      ctrl.setDocument(key, File(img.path));
      final bytes = await img.readAsBytes();
      ctrl.setDocumentBytes(key, bytes, img.name);
    }
  }

  // Live Aadhaar dedup result, shown under the field. Renders nothing until a
  // full 12-digit number has been entered and a check has fired.
  Widget _aadhaarStatus() {
    return Obx(() {
      final state = ctrl.aadhaarCheckState.value;
      if (state == 'IDLE') return const SizedBox.shrink();
      late IconData icon;
      late Color color;
      late String msg;
      bool spin = false;
      switch (state) {
        case 'CHECKING':
          spin = true;
          color = AppColors.textTertiary;
          msg = 'Checking Aadhaar…';
          break;
        case 'NONE':
          icon = Icons.check_circle_rounded;
          color = AppColors.success;
          msg = 'Aadhaar is available';
          break;
        case 'ACTIVE_DUPLICATE':
          icon = Icons.cancel_rounded;
          color = AppColors.danger;
          msg = 'Already registered to an active employee';
          break;
        case 'PENDING_DUPLICATE':
          icon = Icons.cancel_rounded;
          color = AppColors.danger;
          msg = 'A pending onboarding already uses this Aadhaar';
          break;
        case 'REHIRE':
          icon = Icons.history_rounded;
          color = AppColors.warning;
          msg = 'Previously employed here — eligible for rehire';
          break;
        case 'ARCHIVED':
          icon = Icons.inventory_2_outlined;
          color = AppColors.warning;
          msg = 'Matches an archived employee record';
          break;
        case 'UNFINISHED_ATTEMPT':
          // Held by an unfinished draft, not by an employee (BRD §4.1).
          icon = Icons.hourglass_top_rounded;
          color = AppColors.warning;
          msg = 'In an unfinished attempt';
          break;
        default: // ERROR
          icon = Icons.info_outline_rounded;
          color = AppColors.textTertiary;
          msg = "Couldn't verify now — will re-check at submit";
      }
      final row = Padding(
        padding: const EdgeInsets.only(top: 8, left: 4),
        child: Row(children: [
          spin
              ? SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation<Color>(color)))
              : Icon(icon, size: 15, color: color),
          const SizedBox(width: 6),
          Expanded(
              child: Text(msg,
                  style: AppTextStyles.caption
                      .copyWith(color: color, fontWeight: FontWeight.w500))),
        ]),
      );
      final ua = ctrl.aadhaarUnfinished.value;
      if (state == 'UNFINISHED_ATTEMPT' && ua != null) {
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          row,
          _UnfinishedAttemptNotice(ctrl: ctrl, attempt: ua),
        ]);
      }
      return row;
    });
  }

  // Prefer the real picked filename (documentNames) — on Flutter Web the
  // File path is a blob URL, so splitting it shows a meaningless UUID.
  String? _fname(String key) {
    final real = ctrl.documentNames[key];
    if (real != null && real.isNotEmpty) return real;
    final f = ctrl.documents[key];
    if (f == null) return null;
    final p = f.path;
    return p.contains('\\') ? p.split('\\').last : p.split('/').last;
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      AppTextField(
        label: 'Aadhaar Number',
        controller: ctrl.aadhaarController,
        hint: '123456789012',
        required: true,
        keyboardType: TextInputType.number,
        maxLength: 12,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        helperText: '12 digits — encrypted; only last 4 shown after save',
        onChanged: (_) => ctrl.recomputeMissing(),
      ),
      // Live dedup status — updates as the 12th digit is entered.
      _aadhaarStatus(),
      const SizedBox(height: 12),

      // Consent — only shown when 12 digits entered
      ValueListenableBuilder<TextEditingValue>(
        valueListenable: ctrl.aadhaarController,
        builder: (_, val, __) {
          if (val.text.length != 12) return const SizedBox.shrink();
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Obx(() => GestureDetector(
                  onTap: () => ctrl.aadhaarConsentGiven.value =
                      !ctrl.aadhaarConsentGiven.value,
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.infoLight,
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      border:
                          Border.all(color: AppColors.info.withOpacity(0.3)),
                    ),
                    child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 150),
                            width: 20,
                            height: 20,
                            decoration: BoxDecoration(
                              color: ctrl.aadhaarConsentGiven.value
                                  ? AppColors.accent
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: ctrl.aadhaarConsentGiven.value
                                    ? AppColors.accent
                                    : AppColors.textSecondary,
                                width: 1.5,
                              ),
                            ),
                            child: ctrl.aadhaarConsentGiven.value
                                ? const Icon(Icons.check_rounded,
                                    color: Colors.white, size: 13)
                                : null,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: RichText(
                              text: TextSpan(
                                  style: AppTextStyles.bodySmall,
                                  children: [
                                    TextSpan(
                                      text: 'Consent under DPDP Act  ',
                                      style: AppTextStyles.bodySmall.copyWith(
                                          fontWeight: FontWeight.w600,
                                          color: AppColors.info),
                                    ),
                                    const TextSpan(
                                      text: '*',
                                      style: TextStyle(
                                          color: AppColors.danger,
                                          fontWeight: FontWeight.w700),
                                    ),
                                    const TextSpan(
                                      text:
                                          '\nEmployee has consented to recording their Aadhaar for compliance.',
                                    ),
                                  ]),
                            ),
                          ),
                        ]),
                  ),
                )),
          );
        },
      ),

      Text('Aadhaar Documents',
          style: AppTextStyles.label.copyWith(
              color: AppColors.textSecondary, fontWeight: FontWeight.w600)),
      const SizedBox(height: 8),

      Obx(() => DocumentSlotTile(
            label: 'Aadhaar Card (Front)',
            required: true,
            helperText: 'Front side — photo or image file',
            fileName: _fname('AADHAAR_FRONT'),
            onPick: () => _pickDoc(context, 'AADHAAR_FRONT'),
            onClear: () => ctrl.clearDocument('AADHAAR_FRONT'),
          )),
      const SizedBox(height: 8),
      Obx(() => DocumentSlotTile(
            label: 'Aadhaar Card (Back)',
            required: true,
            helperText: 'Back side — photo or image file',
            fileName: _fname('AADHAAR_BACK'),
            onPick: () => _pickDoc(context, 'AADHAAR_BACK'),
            onClear: () => ctrl.clearDocument('AADHAAR_BACK'),
          )),
    ]);
  }
}

// ─────────────────────────────────────────────────────────────────────────────
class _PersonalInfoSection extends StatelessWidget {
  final AddEmployeeController ctrl;
  const _PersonalInfoSection({required this.ctrl});

  // Open the date picker and write the selected date in DD-MM-YYYY format.
  Future<void> _pickDob(BuildContext context) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime.now().subtract(const Duration(days: 365 * 22)),
      firstDate: DateTime(1950),
      lastDate: DateTime.now().subtract(const Duration(days: 365 * 18)),
      // Open on the year list (scrolled to ~22 years back) so the user picks a
      // year in one tap instead of scrolling the day calendar decades back.
      initialDatePickerMode: DatePickerMode.year,
      builder: (ctx, child) => Theme(
        data: ThemeData(
            colorScheme: const ColorScheme.light(primary: AppColors.accent)),
        child: child!,
      ),
    );
    if (picked != null) {
      final pad = (int n) => n.toString().padLeft(2, '0');
      ctrl.dobController.text =
          '${pad(picked.day)}-${pad(picked.month)}-${picked.year}';
      ctrl.recomputeMissing();
    }
  }

  // Compact email/phone availability line. No Obx here — this is called inside
  // the section's outer Obx, so reading the state value at the call site is
  // already reactive. Renders nothing until a check has fired.
  Widget _availRow(String state, String okMsg, String takenMsg) {
    if (state == 'IDLE') return const SizedBox.shrink();
    late IconData icon;
    late Color color;
    late String msg;
    bool spin = false;
    switch (state) {
      case 'CHECKING':
        spin = true;
        color = AppColors.textTertiary;
        msg = 'Checking…';
        break;
      case 'AVAILABLE':
        icon = Icons.check_circle_rounded;
        color = AppColors.success;
        msg = okMsg;
        break;
      case 'TAKEN':
        icon = Icons.cancel_rounded;
        color = AppColors.danger;
        msg = takenMsg;
        break;
      case 'UNFINISHED':
        // Held by an unfinished draft — not "already in use" (BRD §4.1).
        icon = Icons.hourglass_top_rounded;
        color = AppColors.warning;
        msg = 'In an unfinished attempt';
        break;
      default: // ERROR
        icon = Icons.info_outline_rounded;
        color = AppColors.textTertiary;
        msg = "Couldn't verify now — will re-check at submit";
    }
    return Padding(
      padding: const EdgeInsets.only(top: 6, left: 4),
      child: Row(children: [
        spin
            ? SizedBox(
                width: 13,
                height: 13,
                child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation<Color>(color)))
            : Icon(icon, size: 14, color: color),
        const SizedBox(width: 6),
        Expanded(
            child: Text(msg,
                style: AppTextStyles.caption
                    .copyWith(color: color, fontWeight: FontWeight.w500))),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Read employmentType once via Obx at the top level of this section
    return Obx(() {
      final type = ctrl.employmentType.value;
      bool req(String f) => isFieldRequired(type, f,
          isAdmin: true, hasClient: ctrl.selectedClientId.value != null);

      return Column(children: [
        AppTextField(
            label: 'Full Name',
            controller: ctrl.fullNameController,
            hint: 'AMIT KUMAR',
            required: true,
            inputFormatters: [_UpperCaseFormatter()],
            onChanged: (_) => ctrl.recomputeMissing()),
        const SizedBox(height: 12),
        AppTextField(
            label: "Father's / Husband's Name",
            controller: ctrl.fatherHusbandNameController,
            hint: 'As on statutory records',
            required: req('fatherHusbandName'),
            inputFormatters: [_UpperCaseFormatter()],
            onChanged: (_) => ctrl.recomputeMissing()),
        const SizedBox(height: 12),
        AppTextField(
            label: "Mother's Name",
            controller: ctrl.motherNameController,
            hint: 'As on statutory records',
            required: req('motherName'),
            inputFormatters: [_UpperCaseFormatter()],
            onChanged: (_) => ctrl.recomputeMissing()),
        const SizedBox(height: 12),
        AppTextField(
            label: 'Work Email',
            controller: ctrl.emailController,
            hint: 'amit@company.com',
            required: req('email'),
            keyboardType: TextInputType.emailAddress,
            onChanged: (_) => ctrl.recomputeMissing()),
        // Live availability (reads inside the section's outer Obx).
        _availRow(ctrl.emailCheckState.value, 'Email is available',
            'Email already in use'),
        if (ctrl.emailCheckState.value == 'UNFINISHED' &&
            ctrl.emailUnfinished.value != null)
          _UnfinishedAttemptNotice(
              ctrl: ctrl, attempt: ctrl.emailUnfinished.value!),
        const SizedBox(height: 12),
        AppTextField(
            label: 'Phone Number',
            controller: ctrl.phoneController,
            hint: '9876543210',
            required: true,
            keyboardType: TextInputType.phone,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(10),
            ],
            onChanged: (_) => ctrl.recomputeMissing()),
        _availRow(ctrl.phoneCheckState.value, 'Phone is available',
            'Phone already in use'),
        if (ctrl.phoneCheckState.value == 'UNFINISHED' &&
            ctrl.phoneUnfinished.value != null)
          _UnfinishedAttemptNotice(
              ctrl: ctrl, attempt: ctrl.phoneUnfinished.value!),
        const SizedBox(height: 12),
        AppTextField(
            label: 'Second Mobile',
            controller: ctrl.secondaryPhoneController,
            hint: '9876543210',
            required: req('secondaryPhone'),
            keyboardType: TextInputType.phone,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(10),
            ],
            onChanged: (_) => ctrl.recomputeMissing()),
        const SizedBox(height: 12),
        // ── Date of Birth — DD-MM-YYYY, typeable or picker ────────────────
        AppTextField(
            label: 'Date of Birth',
            controller: ctrl.dobController,
            hint: 'DD-MM-YYYY',
            required: true,
            helperText: 'Must be 18 years or older',
            keyboardType: TextInputType.number,
            inputFormatters: [_DateFormatter()],
            suffix: IconButton(
              icon: const Icon(Icons.calendar_today_rounded,
                  color: AppColors.textSecondary, size: 18),
              onPressed: () => _pickDob(context),
            ),
            onChanged: (_) => ctrl.recomputeMissing()),
        const SizedBox(height: 12),
        AppDropdown<String>(
          label: 'Gender',
          value: ctrl.genderValue.value.isEmpty ? null : ctrl.genderValue.value,
          required: true,
          hint: 'Select gender',
          items: const [
            DropdownMenuItem(value: 'MALE', child: Text('Male')),
            DropdownMenuItem(value: 'FEMALE', child: Text('Female')),
            DropdownMenuItem(value: 'OTHER', child: Text('Other')),
            DropdownMenuItem(
                value: 'PREFER_NOT_TO_SAY', child: Text('Prefer not to say')),
          ],
          onChanged: (v) => ctrl.genderValue.value = v ?? '',
        ),
        const SizedBox(height: 12),
        AppDropdown<String>(
          label: 'Marital Status',
          value: ctrl.maritalStatusValue.value.isEmpty
              ? null
              : ctrl.maritalStatusValue.value,
          required: req('maritalStatus'),
          hint: 'Select status',
          items: const [
            DropdownMenuItem(value: 'SINGLE', child: Text('Single')),
            DropdownMenuItem(value: 'MARRIED', child: Text('Married')),
            DropdownMenuItem(value: 'DIVORCED', child: Text('Divorced')),
            DropdownMenuItem(value: 'WIDOWED', child: Text('Widowed')),
            DropdownMenuItem(
                value: 'PREFER_NOT_TO_SAY', child: Text('Prefer not to say')),
          ],
          onChanged: (v) => ctrl.maritalStatusValue.value = v ?? '',
        ),
        const SizedBox(height: 12),
        AppDropdown<String>(
          label: 'Blood Group',
          value: ctrl.bloodGroupValue.value.isEmpty
              ? null
              : ctrl.bloodGroupValue.value,
          required: req('bloodGroup'),
          hint: 'Select blood group',
          items: const [
            DropdownMenuItem(value: 'A+', child: Text('A+')),
            DropdownMenuItem(value: 'A-', child: Text('A-')),
            DropdownMenuItem(value: 'B+', child: Text('B+')),
            DropdownMenuItem(value: 'B-', child: Text('B-')),
            DropdownMenuItem(value: 'AB+', child: Text('AB+')),
            DropdownMenuItem(value: 'AB-', child: Text('AB-')),
            DropdownMenuItem(value: 'O+', child: Text('O+')),
            DropdownMenuItem(value: 'O-', child: Text('O-')),
          ],
          onChanged: (v) {
            ctrl.bloodGroupValue.value = v ?? '';
            // Same controller the API payload already reads.
            ctrl.bloodGroupController.text = v ?? '';
            ctrl.recomputeMissing();
          },
        ),
        const SizedBox(height: 12),
        AppDropdown<String>(
          label: 'Caste / Community',
          value: ctrl.casteValue.value.isEmpty ? null : ctrl.casteValue.value,
          required: req('caste'),
          hint: 'Select caste / community',
          items: const [
            DropdownMenuItem(value: 'GENERAL', child: Text('General')),
            DropdownMenuItem(value: 'OBC', child: Text('OBC')),
            DropdownMenuItem(value: 'SC', child: Text('SC')),
            DropdownMenuItem(value: 'ST', child: Text('ST')),
          ],
          onChanged: (v) {
            ctrl.casteValue.value = v ?? '';
            // Same controller the API payload already reads.
            ctrl.casteController.text = v ?? '';
            ctrl.recomputeMissing();
          },
        ),
        const SizedBox(height: 12),
        AppTextField(
            label: 'Permanent Address',
            controller: ctrl.permanentAddressController,
            hint: 'House / street / city / state / PIN',
            required: true,
            maxLines: 3,
            inputFormatters: [_UpperCaseFormatter()],
            onChanged: (_) => ctrl.recomputeMissing()),
        const SizedBox(height: 8),
        // ── "Same as permanent address" checkbox ──────────────────────────
        // Unticked (default): both addresses are typed separately.
        // Ticked: current address is copied from permanent and locked.
        Obx(() => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () =>
                  ctrl.sameAsPermAddress.value = !ctrl.sameAsPermAddress.value,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(
                      color: ctrl.sameAsPermAddress.value
                          ? AppColors.accent
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: ctrl.sameAsPermAddress.value
                            ? AppColors.accent
                            : AppColors.border,
                        width: 1.5,
                      ),
                    ),
                    child: ctrl.sameAsPermAddress.value
                        ? const Icon(Icons.check_rounded,
                            color: Colors.white, size: 13)
                        : null,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('Current address same as permanent address',
                        style: AppTextStyles.bodySmall
                            .copyWith(color: AppColors.textSecondary)),
                  ),
                ]),
              ),
            )),
        const SizedBox(height: 8),
        Obx(() {
          final same = ctrl.sameAsPermAddress.value;
          // Locked (not tappable, dimmed) while the checkbox is ticked.
          return AbsorbPointer(
            absorbing: same,
            child: Opacity(
              opacity: same ? 0.6 : 1.0,
              child: AppTextField(
                label: 'Current Address',
                controller: ctrl.currentAddressController,
                hint: same
                    ? 'Same as permanent address'
                    : 'House / street / city / state / PIN',
                required: true,
                maxLines: 3,
                inputFormatters: [_UpperCaseFormatter()],
                onChanged: (_) => ctrl.recomputeMissing(),
              ),
            ),
          );
        }),
      ]);
    });
  }
}

// ─────────────────────────────────────────────────────────────────────────────
class _JobDetailsSection extends StatelessWidget {
  final AddEmployeeController ctrl;
  const _JobDetailsSection({required this.ctrl});

  // Open a date picker and write DD-MM-YYYY into the controller.
  Future<void> _pickDate(BuildContext context, TextEditingController c,
      {VoidCallback? onPicked}) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime.now(),
      firstDate: DateTime(2020),
      lastDate: DateTime(2030),
      builder: (ctx, child) => Theme(
        data: ThemeData(
            colorScheme: const ColorScheme.light(primary: AppColors.accent)),
        child: child!,
      ),
    );
    if (picked != null) {
      final pad = (int n) => n.toString().padLeft(2, '0');
      c.text = '${pad(picked.day)}-${pad(picked.month)}-${picked.year}';
      onPicked?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      // ── Joining Date — DD-MM-YYYY, typeable or picker ─────────────────
      AppTextField(
          label: 'Joining Date',
          controller: ctrl.joiningDateController,
          hint: 'DD-MM-YYYY',
          required: true,
          keyboardType: TextInputType.number,
          inputFormatters: [_DateFormatter()],
          suffix: IconButton(
            icon: const Icon(Icons.calendar_today_rounded,
                color: AppColors.textSecondary, size: 18),
            onPressed: () => _pickDate(context, ctrl.joiningDateController,
                onPicked: ctrl.recomputeMissing),
          ),
          onChanged: (_) => ctrl.recomputeMissing()),
      const SizedBox(height: 12),
      // Confirmation date disabled for now — uncomment to restore.
      // // ── Confirmation Date — DD-MM-YYYY, typeable or picker ────────────
      // AppTextField(
      //     label: 'Confirmation Date',
      //     controller: ctrl.confirmationDateController,
      //     hint: 'Auto-set to joining + 6 months',
      //     helperText: 'Auto-computed — adjust if needed',
      //     keyboardType: TextInputType.number,
      //     inputFormatters: [_DateFormatter()],
      //     suffix: IconButton(
      //       icon: const Icon(Icons.calendar_today_rounded,
      //           color: AppColors.textSecondary, size: 18),
      //       onPressed: () => _pickDate(context, ctrl.confirmationDateController,
      //           onPicked: ctrl.markConfirmationTouched),
      //     ),
      //     onChanged: (_) => ctrl.markConfirmationTouched()),
      // const SizedBox(height: 12),

      // ── Client ── (API: POST /api/v1/client-companies/list) ──────────────
      Obx(() {
        final loading = ctrl.loadingDropdowns.value;
        final items = ctrl.clients;
        return AppDropdown<int>(
          label: 'Client',
          value: ctrl.selectedClientId.value,
          required: true,
          enabled: !loading && items.isNotEmpty,
          hint: loading
              ? 'Loading clients…'
              : (items.isEmpty ? 'No clients available' : 'Select client'),
          helperText: loading ? null : null,
          items: items
              .map((c) => DropdownMenuItem<int>(
                    value: c.id,
                    child: Text(
                      c.clientCode != null && c.clientCode!.isNotEmpty
                          ? '${c.clientName} (${c.clientCode})'
                          : c.clientName,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ))
              .toList(),
          onChanged: (v) => ctrl.selectedClientId.value = v,
        );
      }),
      const SizedBox(height: 12),

      // ── Branch / Location ── (API: GET /api/v1/branches?activeOnly=true) ─
      Obx(() {
        final loading = ctrl.loadingDropdowns.value;
        final clientPicked = ctrl.selectedClientId.value != null;
        final items = ctrl.filteredBranches;
        return AppDropdown<int>(
          label: 'Branch / Location',
          value: ctrl.selectedBranchId.value,
          required: true,
          enabled: clientPicked && !loading,
          hint: !clientPicked
              ? 'Select client first'
              : (loading
                  ? 'Loading branches…'
                  : (items.isEmpty
                      ? 'No branches for this client'
                      : 'Select branch')),
          items: items
              .map((b) => DropdownMenuItem<int>(
                    value: b.id,
                    child: Text(
                      b.branchCode != null && b.branchCode!.isNotEmpty
                          ? '${b.branchName} (${b.branchCode})'
                          : b.branchName,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ))
              .toList(),
          onChanged: (v) => ctrl.selectedBranchId.value = v,
        );
      }),
      const SizedBox(height: 12),

      // ── Department ── (API: GET /api/v1/branches/{id}/effective-depts) ───
      Obx(() {
        final branchPicked = ctrl.selectedBranchId.value != null;
        final loading = ctrl.loadingBranchDepts.value;
        final items = ctrl.departments;
        return AppDropdown<int>(
          label: 'Department',
          value: ctrl.selectedDepartmentId.value,
          required: false, // Department is optional
          enabled: branchPicked && !loading,
          hint: !branchPicked
              ? 'Select branch first'
              : (loading
                  ? 'Loading departments…'
                  : (items.isEmpty
                      ? 'No departments for this branch'
                      : 'Select department (optional)')),
          items: items
              .map((d) => DropdownMenuItem<int>(
                    value: d.id,
                    child: Text(
                      d.departmentName,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ))
              .toList(),
          onChanged: (v) => ctrl.selectedDepartmentId.value = v,
        );
      }),
      const SizedBox(height: 12),

      // ── Designation ── (API: POST /api/v1/designations/list) ─────────────
      Obx(() {
        final loading = ctrl.loadingDropdowns.value;
        final items = ctrl.filteredDesignations;
        return AppDropdown<int>(
          label: 'Designation',
          value: ctrl.selectedDesignationId.value,
          required: false, // Designation is optional
          enabled: !loading && items.isNotEmpty,
          hint: loading
              ? 'Loading designations…'
              : (items.isEmpty
                  ? 'No designations available'
                  : 'Select designation'),
          items: items
              .map((d) => DropdownMenuItem<int>(
                    value: d.id,
                    child: Text(
                      d.designationName,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ))
              .toList(),
          onChanged: (v) => ctrl.selectedDesignationId.value = v,
        );
      }),
    ]);
  }
}

// ─────────────────────────────────────────────────────────────────────────────
class _BankTaxSection extends StatelessWidget {
  final AddEmployeeController ctrl;
  const _BankTaxSection({required this.ctrl});

  // The list lives on the controller so the IFSC auto-fill can map an API bank
  // name onto exactly the same entries this dropdown offers.
  static const _banks = AddEmployeeController.bankOptions;

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      AppTextField(
          label: 'Bank Account Number',
          controller: ctrl.bankAccountController,
          hint: 'Enter account number',
          required: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          onChanged: (_) => ctrl.recomputeMissing()),
      const SizedBox(height: 12),
      Obx(() => AppDropdown<String>(
            label: 'Bank Name',
            value: ctrl.bankNameValue.value.isEmpty
                ? null
                : ctrl.bankNameValue.value,
            hint: 'Select bank',
            required: true,
            items: _banks
                .map((b) => DropdownMenuItem(value: b, child: Text(b)))
                .toList(),
            onChanged: (v) => ctrl.bankNameValue.value = v ?? '',
          )),
      const SizedBox(height: 12),
      AppTextField(
          label: 'IFSC Code',
          controller: ctrl.ifscController,
          hint: 'SBIN0001234',
          required: true,
          helperText: 'Format: SBIN0001234 (11 characters)',
          maxLength: 11, // hard stop at 11 characters
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9]')),
            LengthLimitingTextInputFormatter(11), // max 11 characters
            _UpperCaseFormatter(),
          ],
          onChanged: (_) => ctrl.recomputeMissing()),
      // Live IFSC directory lookup — fills Bank Name + Branch below.
      _IfscStatus(ctrl: ctrl),
      const SizedBox(height: 12),
      AppTextField(
          label: 'Branch Name',
          controller: ctrl.bankBranchController,
          hint: 'Filled in from the IFSC',
          helperText: 'Optional — filled in from the IFSC when it is found'),
      const SizedBox(height: 12),
      Obx(() => AppTextField(
            label: 'PAN Number',
            controller: ctrl.panController,
            hint: 'ABCDE1234F',
            required: isFieldRequired(ctrl.employmentType.value, 'pan'),
            helperText: 'Format: ABCDE1234F (10 characters)',
            maxLength: 10, // hard stop at 10 characters
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9]')),
              LengthLimitingTextInputFormatter(10), // max 10 characters
              _UpperCaseFormatter(),
            ],
            onChanged: (_) => ctrl.recomputeMissing(),
          )),
      const SizedBox(height: 12),
      AppTextField(
          label: 'UAN (PF Account)',
          controller: ctrl.uanController,
          hint: '100123456789',
          keyboardType: TextInputType.number,
          maxLength: 12, // hard stop at 12 digits
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(12),
          ],
          // Needed for the 12-digit completeness check to re-evaluate.
          onChanged: (_) => ctrl.recomputeMissing(),
          helperText: 'Optional — 12 digits'),
      const SizedBox(height: 12),
      AppTextField(
          label: 'PF Account Number',
          controller: ctrl.pfController,
          hint: 'DL/CPM/1234567/000/0000123',
          inputFormatters: [_UpperCaseFormatter()],
          helperText: 'Optional'),
      const SizedBox(height: 12),
      AppTextField(
          label: 'ESIC Number',
          controller: ctrl.esicController,
          hint: '3112345678',
          keyboardType: TextInputType.number,
          maxLength: 10, // hard stop at 10 digits
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(10),
          ],
          // Needed for the 10-digit completeness check to re-evaluate.
          onChanged: (_) => ctrl.recomputeMissing(),
          helperText: 'Optional — 10 digits'),
    ]);
  }
}

/// Reference line shown under the IFSC field, mirroring the web portal:
///
///   State Bank of India · HAJIGANJ, PATNA (BIHAR)
///   branch details from the IFSC directory; the account itself is not verified.
///
/// Renders nothing until a syntactically valid IFSC has been typed and the
/// lookup has fired, so a half-typed code never shows an error.
class _IfscStatus extends StatelessWidget {
  final AddEmployeeController ctrl;
  const _IfscStatus({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final state = ctrl.ifscCheckState.value;
      if (state == 'IDLE') return const SizedBox.shrink();

      // CHECKING — spinner only, no verdict yet.
      if (state == 'CHECKING') {
        return Padding(
          padding: const EdgeInsets.only(top: 8, left: 4),
          child: Row(children: [
            SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: const AlwaysStoppedAnimation<Color>(
                        AppColors.textTertiary))),
            const SizedBox(width: 6),
            Text('Looking up IFSC…',
                style: AppTextStyles.caption.copyWith(
                    color: AppColors.textTertiary,
                    fontWeight: FontWeight.w500)),
          ]),
        );
      }

      // FOUND — bank/branch summary plus the "IFSC only" disclaimer.
      if (state == 'FOUND') {
        return Padding(
          padding: const EdgeInsets.only(top: 8, left: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Icon(Icons.check_circle_rounded,
                size: 15, color: AppColors.success),
            const SizedBox(width: 6),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(ctrl.ifscSummary,
                      style: AppTextStyles.caption.copyWith(
                          color: AppColors.success,
                          fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(
                      'Branch details from the IFSC directory; the account '
                      'itself is not verified.',
                      style: AppTextStyles.caption
                          .copyWith(color: AppColors.textTertiary)),
                ],
              ),
            ),
          ]),
        );
      }

      // NOT_FOUND / ERROR — never blocks submit; the backend validates again.
      final notFound = state == 'NOT_FOUND';
      return Padding(
        padding: const EdgeInsets.only(top: 8, left: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(
              notFound
                  ? Icons.error_outline_rounded
                  : Icons.info_outline_rounded,
              size: 15,
              color: notFound ? AppColors.warning : AppColors.textTertiary),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
                notFound
                    ? "This IFSC isn't in the directory — check the code, or "
                        'fill the bank details in yourself.'
                    : "Couldn't look up the IFSC right now — you can still "
                        'fill the bank details in yourself.',
                style: AppTextStyles.caption.copyWith(
                    color:
                        notFound ? AppColors.warning : AppColors.textTertiary,
                    fontWeight: FontWeight.w500)),
          ),
        ]),
      );
    });
  }
}

class _UpperCaseFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue o, TextEditingValue n) =>
      n.copyWith(text: n.text.toUpperCase());
}

// ─────────────────────────────────────────────────────────────────────────────
class _DocumentsSection extends StatelessWidget {
  final AddEmployeeController ctrl;
  const _DocumentsSection({required this.ctrl});

  Future<void> _pick(BuildContext context, String key) async {
    final src = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const _PickerSheet(title: 'Upload Document'),
    );
    if (src == null) return;
    final img = await ImagePicker().pickImage(source: src, imageQuality: 90);
    if (img != null) {
      ctrl.setDocument(key, File(img.path));
      final bytes = await img.readAsBytes();
      ctrl.setDocumentBytes(key, bytes, img.name);
    }
  }

  // Prefer the real picked filename (documentNames) — on Flutter Web the
  // File path is a blob URL, so splitting it shows a meaningless UUID.
  String? _fname(String key) {
    final real = ctrl.documentNames[key];
    if (real != null && real.isNotEmpty) return real;
    final f = ctrl.documents[key];
    if (f == null) return null;
    final p = f.path;
    return p.contains('\\') ? p.split('\\').last : p.split('/').last;
  }

  static const _slots = [
    ('PAN_CARD', 'PAN Card', 'Required when PAN number is entered'),
    ('BANK_PROOF', 'Bank Account Copy', 'Cancelled cheque or passbook'),
    ('MARK_SHEET', 'Mark Sheet', 'Latest qualifying mark sheet'),
    ('SIGNATURE', 'Signature', 'Specimen signature image'),
    ('OFFER_LETTER', 'Offer Letter', 'Optional'),
  ];

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: AppColors.infoLight,
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: Row(children: [
          const Icon(Icons.info_outline_rounded,
              color: AppColors.info, size: 14),
          const SizedBox(width: 8),
          Expanded(
            child: Text('Aadhaar documents are in the Identity section above.',
                style: AppTextStyles.caption.copyWith(color: AppColors.info)),
          ),
        ]),
      ),
      const SizedBox(height: 12),
      ..._slots.map((slot) => Obx(() {
            final required =
                isDocRequired(ctrl.employmentType.value, slot.$1) ||
                    (slot.$1 == 'PAN_CARD' &&
                        ctrl.panController.text.trim().isNotEmpty);
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: DocumentSlotTile(
                label: slot.$2,
                helperText: slot.$3,
                required: required,
                fileName: _fname(slot.$1),
                onPick: () => _pick(context, slot.$1),
                onClear: () => ctrl.clearDocument(slot.$1),
              ),
            );
          })),
    ]);
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// SUCCESS SHEET
// ═══════════════════════════════════════════════════════════════════════════════
class _SuccessSheet extends StatelessWidget {
  final String name;
  final String employeeCode;
  final String? tempPassword;
  final Map<String, Map<String, dynamic>> stepResults;
  // Finish's new fields (BRD §4.1 §5). loginSetupKnown is false against an
  // older server that doesn't send loginSetup — then nothing extra shows.
  final bool loginSetupKnown;
  final String? loginSetup;
  final bool? roleAssigned;
  final String? finalizeMessage;
  const _SuccessSheet(
      {required this.name,
      required this.employeeCode,
      this.tempPassword,
      required this.stepResults,
      this.loginSetupKnown = false,
      this.loginSetup,
      this.roleAssigned,
      this.finalizeMessage});

  /// The login line for `loginSetup` — null when nothing extra is needed.
  String? get _loginNote {
    if (!loginSetupKnown) return null;
    switch (loginSetup) {
      case 'CREATED':
        return null; // the one-time password below, as today
      case 'ALREADY_EXISTED':
        return 'The login exists, but its one-time password cannot be shown '
            'again. Reset it from Settings → Users.';
      case 'NOT_CREATED':
        return 'The login could not be created. Create it from Settings → '
            'Users → Generate Login.';
      case 'AT_APPROVAL':
        final m = finalizeMessage?.trim() ?? '';
        return m.isNotEmpty
            ? m
            : 'Sent for approval. The employee code is given when the '
                'onboarding is approved.';
      default: // null
        return 'The login could not be checked just now. See Settings → Users.';
    }
  }

  Widget _note(String text, Color color, Color bg, IconData icon) {
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: color.withOpacity(0.3))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, color: color, size: 18),
        const SizedBox(width: 8),
        Expanded(
            child: Text(text,
                style: AppTextStyles.caption
                    .copyWith(color: AppColors.textPrimary))),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final anyFailed = stepResults.values.any((s) => s['status'] == 'FAILED');
    // Cap the sheet to 85% of the screen and let its whole body scroll, so a
    // tall result list (or a short window) can never overflow. Bottom padding
    // clears the device gesture / navigation bar.
    final maxHeight = MediaQuery.of(context).size.height * 0.85;
    final bottomSafe = MediaQuery.of(context).viewPadding.bottom;
    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
      padding: EdgeInsets.fromLTRB(24, 16, 24, 24 + bottomSafe),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.only(
            topLeft: Radius.circular(24), topRight: Radius.circular(24)),
      ),
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                  color: AppColors.border,
                  borderRadius: BorderRadius.circular(100))),
          const SizedBox(height: 24),
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
                color:
                    anyFailed ? AppColors.warningLight : AppColors.successLight,
                borderRadius: BorderRadius.circular(32)),
            child: Icon(
                anyFailed ? Icons.warning_amber_rounded : Icons.check_rounded,
                color: anyFailed ? AppColors.warning : AppColors.success,
                size: 36),
          ),
          const SizedBox(height: 16),
          Text(anyFailed ? 'Created with warnings' : 'Employee Created!',
              style: AppTextStyles.headingLarge),
          const SizedBox(height: 6),
          Text(name.isEmpty ? 'New Employee' : name,
              style: AppTextStyles.bodyLarge
                  .copyWith(color: AppColors.textSecondary)),
          if (employeeCode.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text('Code: $employeeCode',
                style: AppTextStyles.bodyMedium.copyWith(
                    color: AppColors.accent,
                    fontWeight: FontWeight.w600,
                    fontFamily: 'monospace')),
          ],
          if (tempPassword != null && tempPassword!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                  color: AppColors.infoLight,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(color: AppColors.info.withOpacity(0.3))),
              child: Row(children: [
                const Icon(Icons.key_rounded, color: AppColors.info, size: 18),
                const SizedBox(width: 8),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text('Temporary Password',
                          style: AppTextStyles.caption
                              .copyWith(color: AppColors.info)),
                      Text(tempPassword!,
                          style: AppTextStyles.bodyMedium.copyWith(
                              fontWeight: FontWeight.w700,
                              fontFamily: 'monospace',
                              color: AppColors.textPrimary)),
                    ])),
                IconButton(
                    icon: const Icon(Icons.copy_rounded,
                        size: 18, color: AppColors.info),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: tempPassword!));
                      Get.snackbar('Copied', 'Password copied to clipboard',
                          snackPosition: SnackPosition.BOTTOM,
                          margin: const EdgeInsets.all(16));
                    }),
              ]),
            ),
          ],
          if (_loginNote != null)
            _note(
                _loginNote!,
                loginSetup == 'AT_APPROVAL'
                    ? AppColors.info
                    : AppColors.warning,
                loginSetup == 'AT_APPROVAL'
                    ? AppColors.infoLight
                    : AppColors.warningLight,
                loginSetup == 'AT_APPROVAL'
                    ? Icons.hourglass_top_rounded
                    : Icons.key_off_rounded),
          if (roleAssigned == false)
            _note(
                'No access role could be given. Give one in the Access editor.',
                AppColors.warning,
                AppColors.warningLight,
                Icons.admin_panel_settings_outlined),
          // Step results — the whole sheet scrolls, so no inner height cap.
          if (stepResults.isNotEmpty) ...[
            const SizedBox(height: 16),
            Column(
              children: stepResults.entries.map((e) {
                final s = e.value;
                final isOk = s['status'] == 'SUCCESS';
                final isFail = s['status'] == 'FAILED';
                return Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Row(children: [
                      Icon(
                          isOk
                              ? Icons.check_circle_rounded
                              : isFail
                                  ? Icons.cancel_rounded
                                  : Icons.remove_circle_outline_rounded,
                          color: isOk
                              ? AppColors.success
                              : isFail
                                  ? AppColors.danger
                                  : AppColors.textTertiary,
                          size: 16),
                      const SizedBox(width: 8),
                      Expanded(
                          child: Text(s['label'] ?? e.key,
                              style: AppTextStyles.caption.copyWith(
                                  color: isFail
                                      ? AppColors.danger
                                      : AppColors.textSecondary))),
                    ]));
              }).toList(),
            ),
          ],
          const SizedBox(height: 28),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.accent,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.md)),
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              onPressed: () {
                Get.back(); // close this sheet
                TabSwitcher.switchTo(1); // stay on the Employees list
              },
              child: Text('Done',
                  style:
                      AppTextStyles.buttonLarge.copyWith(color: Colors.white)),
            ),
          ),
        ]),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// FAMILY MEMBERS SECTION
// ═══════════════════════════════════════════════════════════════════════════════
class _FamilyMembersSection extends StatelessWidget {
  final AddEmployeeController ctrl;
  const _FamilyMembersSection({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      // Mandatory — shown until the first member is added.
      Obx(() => ctrl.familyMissing
          ? Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.warningLight,
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              child: Row(children: [
                const Icon(Icons.info_outline_rounded,
                    color: AppColors.warning, size: 16),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                      'Required — add at least one family member to create '
                      'the employee.',
                      style: AppTextStyles.caption.copyWith(
                          color: AppColors.warning,
                          fontWeight: FontWeight.w600)),
                ),
              ]),
            )
          : const SizedBox.shrink()),
      Obx(() => Column(children: [
            ...ctrl.familyMembers.asMap().entries.map((e) {
              final i = e.key;
              final m = e.value;
              return Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.background,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(color: AppColors.border),
                ),
                child: Row(children: [
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text(m['fullName'] ?? '',
                            style: AppTextStyles.bodySmall
                                .copyWith(fontWeight: FontWeight.w600)),
                        Text(
                            '${m['relationship'] ?? ''} ${m['isNominee'] == true ? '· Nominee ${m['nomineeSharePercent'] ?? 0}%' : ''}',
                            style: AppTextStyles.caption
                                .copyWith(color: AppColors.textSecondary)),
                        if (m['phone'] != null &&
                            m['phone'].toString().isNotEmpty)
                          Text(m['phone'],
                              style: AppTextStyles.caption
                                  .copyWith(color: AppColors.textTertiary)),
                      ])),
                  IconButton(
                      icon: const Icon(Icons.delete_outline_rounded,
                          color: AppColors.danger, size: 18),
                      onPressed: () => ctrl.familyMembers.removeAt(i)),
                ]),
              );
            }),
          ])),
      const SizedBox(height: 8),
      SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
            label: const Text('Add Family Member'),
            style: OutlinedButton.styleFrom(
              side: const BorderSide(color: AppColors.accent),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md)),
              padding: const EdgeInsets.symmetric(vertical: 12),
            ),
            onPressed: () => _showAddFamilySheet(context),
          )),
    ]);
  }

  void _showAddFamilySheet(BuildContext context) {
    final nameCtrl = TextEditingController();
    final dobCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final emailCtrl = TextEditingController();
    final aadhaarCtrl = TextEditingController();
    final shareCtrl = TextEditingController();
    final notesCtrl = TextEditingController();
    final relationship = ''.obs;
    final gender = ''.obs;
    final isNominee = false.obs;
    final isDependent = false.obs;
    final isEmergency = false.obs;

    // Relationship → gender auto-mapping. Gendered relationships pick the
    // gender for the user; SPOUSE/OTHER stay manual.
    const maleRels = {'FATHER', 'SON', 'BROTHER'};
    const femaleRels = {'MOTHER', 'DAUGHTER', 'SISTER'};

    // Native date picker for DOB — writes DD-MM-YYYY into the controller.
    // The calendar opens relative to the EMPLOYEE's own date of birth and the
    // chosen relationship: a parent opens on an older year (and can't be born
    // after the employee), a child on a younger one. Opens in year mode so the
    // user taps a year instead of scrolling decades.
    Future<void> pickDob() async {
      final now = DateTime.now();

      // Parse the employee's DOB (stored as DD-MM-YYYY) into a DateTime.
      DateTime? empDob;
      final t = ctrl.dobController.text.trim();
      if (t.length == 10) {
        final p = t.split('-');
        if (p.length == 3) {
          empDob = DateTime.tryParse('${p[2]}-${p[1]}-${p[0]}');
        }
      }

      const parents = {'FATHER', 'MOTHER'};
      const children = {'SON', 'DAUGHTER'};
      final rel = relationship.value;

      DateTime first = DateTime(1920);
      DateTime last = now;
      DateTime initial;

      if (empDob != null && parents.contains(rel)) {
        // A parent is older than the employee.
        last = empDob;
        initial = DateTime(empDob.year - 28, empDob.month, empDob.day);
      } else if (empDob != null && children.contains(rel)) {
        // A child is younger than the employee.
        first = empDob;
        initial = DateTime(empDob.year + 22, empDob.month, empDob.day);
      } else if (empDob != null) {
        // Spouse / sibling / other — around the employee's own age.
        initial = empDob;
      } else {
        // Employee DOB not filled yet — sensible adult default.
        initial = DateTime(now.year - 30);
      }
      // Keep the opening date within the allowed range.
      if (initial.isBefore(first)) initial = first;
      if (initial.isAfter(last)) initial = last;

      final picked = await showDatePicker(
        context: context,
        initialDate: initial,
        firstDate: first,
        lastDate: last,
        initialDatePickerMode: DatePickerMode.year,
        builder: (ctx, child) => Theme(
          data: ThemeData(
              colorScheme: const ColorScheme.light(primary: AppColors.accent)),
          child: child!,
        ),
      );
      if (picked != null) {
        final pad = (int n) => n.toString().padLeft(2, '0');
        dobCtrl.text = '${pad(picked.day)}-${pad(picked.month)}-${picked.year}';
      }
    }

    Get.bottomSheet(
      isScrollControlled: true,
      Container(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.85),
        padding: EdgeInsets.fromLTRB(
            20, 16, 20, 16 + MediaQuery.of(context).viewInsets.bottom),
        decoration: const BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.only(
                topLeft: Radius.circular(24), topRight: Radius.circular(24))),
        child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                  color: AppColors.border,
                  borderRadius: BorderRadius.circular(100))),
          const SizedBox(height: 16),
          Text('Add Family Member', style: AppTextStyles.headingMedium),
          const SizedBox(height: 16),
          Obx(() => DropdownButtonFormField<String>(
                value: relationship.value.isEmpty ? null : relationship.value,
                decoration: const InputDecoration(
                    labelText: 'Relationship *', border: OutlineInputBorder()),
                items: [
                  'FATHER',
                  'MOTHER',
                  'SPOUSE',
                  'SON',
                  'DAUGHTER',
                  'BROTHER',
                  'SISTER',
                  'OTHER'
                ]
                    .map((v) => DropdownMenuItem(value: v, child: Text(v)))
                    .toList(),
                onChanged: (v) {
                  relationship.value = v ?? '';
                  // Auto-select gender for gendered relationships.
                  if (maleRels.contains(v)) {
                    gender.value = 'MALE';
                  } else if (femaleRels.contains(v)) {
                    gender.value = 'FEMALE';
                  }
                },
              )),
          const SizedBox(height: 12),
          TextField(
              controller: nameCtrl,
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [_UpperCaseFormatter()],
              decoration: const InputDecoration(
                  labelText: 'Full Name *', border: OutlineInputBorder())),
          const SizedBox(height: 12),
          // DOB — typeable (DD-MM-YYYY) or pick from calendar.
          TextField(
              controller: dobCtrl,
              keyboardType: TextInputType.number,
              inputFormatters: [_DateFormatter()],
              decoration: InputDecoration(
                  labelText: 'Date of Birth (DD-MM-YYYY) *',
                  hintText: 'DD-MM-YYYY',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                      icon: const Icon(Icons.calendar_today_rounded, size: 18),
                      onPressed: pickDob))),
          const SizedBox(height: 12),
          Obx(() => DropdownButtonFormField<String>(
                value: gender.value.isEmpty ? null : gender.value,
                decoration: const InputDecoration(
                    labelText: 'Gender', border: OutlineInputBorder()),
                items: ['MALE', 'FEMALE', 'OTHER']
                    .map((v) => DropdownMenuItem(value: v, child: Text(v)))
                    .toList(),
                onChanged: (v) => gender.value = v ?? '',
              )),
          const SizedBox(height: 12),
          TextField(
              controller: phoneCtrl,
              decoration: const InputDecoration(
                  labelText: 'Phone *', border: OutlineInputBorder()),
              keyboardType: TextInputType.phone,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(10),
              ]),
          const SizedBox(height: 12),
          TextField(
              controller: emailCtrl,
              decoration: const InputDecoration(
                  labelText: 'Email', border: OutlineInputBorder()),
              keyboardType: TextInputType.emailAddress),
          const SizedBox(height: 12),
          TextField(
              controller: aadhaarCtrl,
              decoration: const InputDecoration(
                  labelText: 'Aadhaar Number *', border: OutlineInputBorder()),
              keyboardType: TextInputType.number,
              maxLength: 12,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly]),
          const SizedBox(height: 8),
          Obx(() => CheckboxListTile(
              title: const Text('Is Dependent'),
              value: isDependent.value,
              onChanged: (v) => isDependent.value = v ?? false,
              controlAffinity: ListTileControlAffinity.leading,
              dense: true)),
          Obx(() => CheckboxListTile(
              title: const Text('Is Emergency Contact'),
              value: isEmergency.value,
              onChanged: (v) => isEmergency.value = v ?? false,
              controlAffinity: ListTileControlAffinity.leading,
              dense: true)),
          Obx(() => CheckboxListTile(
              title: const Text('Is Nominee'),
              value: isNominee.value,
              onChanged: (v) => isNominee.value = v ?? false,
              controlAffinity: ListTileControlAffinity.leading,
              dense: true)),
          Obx(() => isNominee.value
              ? Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: TextField(
                      controller: shareCtrl,
                      decoration: const InputDecoration(
                          labelText: 'Nominee Share %',
                          border: OutlineInputBorder()),
                      keyboardType: TextInputType.number))
              : const SizedBox.shrink()),
          const SizedBox(height: 12),
          TextField(
              controller: notesCtrl,
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [_UpperCaseFormatter()],
              decoration: const InputDecoration(
                  labelText: 'Notes', border: OutlineInputBorder()),
              maxLines: 2),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(
                child: OutlinedButton(
                    onPressed: Get.back, child: const Text('Cancel'))),
            const SizedBox(width: 12),
            Expanded(
                child: ElevatedButton(
              style:
                  ElevatedButton.styleFrom(backgroundColor: AppColors.accent),
              onPressed: () {
                final dobDisplay = dobCtrl.text.trim();
                // Convert DD-MM-YYYY → YYYY-MM-DD for the API payload
                final dobApi = _toApi(dobDisplay);
                final phone = phoneCtrl.text.trim();
                final aadhaar = aadhaarCtrl.text.trim();
                // DOB, phone and Aadhaar are now mandatory (alongside name +
                // relationship). The message names exactly what is empty —
                // it used to list all five every time, which hid the one
                // field actually missing (usually the Relationship dropdown
                // or the DOB, both scrolled out of view at the top).
                final missing = <String>[
                  if (relationship.value.isEmpty) 'Relationship',
                  if (nameCtrl.text.trim().isEmpty) 'Full Name',
                  if (dobDisplay.isEmpty) 'Date of Birth',
                  if (phone.isEmpty) 'Phone',
                  if (aadhaar.isEmpty) 'Aadhaar Number',
                ];
                if (missing.isNotEmpty) {
                  Get.snackbar('Missing',
                      'Please fill: ${missing.join(', ')} (at the top of this form)',
                      backgroundColor: AppColors.warning,
                      colorText: Colors.white,
                      snackPosition: SnackPosition.BOTTOM,
                      margin: const EdgeInsets.all(16));
                  return;
                }
                if (dobDisplay.length != 10) {
                  Get.snackbar('Invalid', 'Date of birth must be DD-MM-YYYY',
                      backgroundColor: AppColors.warning,
                      colorText: Colors.white,
                      snackPosition: SnackPosition.BOTTOM,
                      margin: const EdgeInsets.all(16));
                  return;
                }
                if (phone.length != 10) {
                  Get.snackbar('Invalid', 'Phone must be 10 digits',
                      backgroundColor: AppColors.warning,
                      colorText: Colors.white,
                      snackPosition: SnackPosition.BOTTOM,
                      margin: const EdgeInsets.all(16));
                  return;
                }
                if (aadhaar.length != 12) {
                  Get.snackbar('Invalid', 'Aadhaar must be 12 digits',
                      backgroundColor: AppColors.warning,
                      colorText: Colors.white,
                      snackPosition: SnackPosition.BOTTOM,
                      margin: const EdgeInsets.all(16));
                  return;
                }
                ctrl.familyMembers.add({
                  'relationship': relationship.value,
                  'fullName': nameCtrl.text.trim(),
                  'dateOfBirth': dobApi, // API receives YYYY-MM-DD
                  'gender': gender.value.isNotEmpty ? gender.value : null,
                  'occupation': null,
                  'phone': phone,
                  'email': emailCtrl.text.trim().isNotEmpty
                      ? emailCtrl.text.trim()
                      : null,
                  'isDependent': isDependent.value,
                  'isEmergencyContact': isEmergency.value,
                  'aadhaarNumber': aadhaar,
                  'isNominee': isNominee.value,
                  'nomineeSharePercent': isNominee.value
                      ? (int.tryParse(shareCtrl.text.trim()) ?? 0)
                      : null,
                  'notes': notesCtrl.text.trim().isNotEmpty
                      ? notesCtrl.text.trim()
                      : null,
                });
                Get.back();
              },
              child: const Text('Add', style: TextStyle(color: Colors.white)),
            )),
          ]),
          const SizedBox(height: 8),
        ])),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// EMERGENCY CONTACTS SECTION
// ═══════════════════════════════════════════════════════════════════════════════
class _EmergencyContactsSection extends StatelessWidget {
  final AddEmployeeController ctrl;
  const _EmergencyContactsSection({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Obx(() => Column(children: [
            ...ctrl.emergencyContacts.asMap().entries.map((e) {
              final i = e.key;
              final c = e.value;
              return Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.background,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(color: AppColors.border),
                ),
                child: Row(children: [
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text(c['contactName'] ?? '',
                            style: AppTextStyles.bodySmall
                                .copyWith(fontWeight: FontWeight.w600)),
                        Text(
                            '${c['relationship'] ?? ''} ${c['isPrimary'] == true ? '· Primary' : ''}',
                            style: AppTextStyles.caption
                                .copyWith(color: AppColors.textSecondary)),
                        Text(c['phone'] ?? '',
                            style: AppTextStyles.caption
                                .copyWith(color: AppColors.textTertiary)),
                      ])),
                  IconButton(
                      icon: const Icon(Icons.delete_outline_rounded,
                          color: AppColors.danger, size: 18),
                      onPressed: () => ctrl.emergencyContacts.removeAt(i)),
                ]),
              );
            }),
          ])),
      const SizedBox(height: 8),
      SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            icon: const Icon(Icons.emergency_rounded, size: 18),
            label: const Text('Add Emergency Contact'),
            style: OutlinedButton.styleFrom(
              side: const BorderSide(color: AppColors.danger),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md)),
              padding: const EdgeInsets.symmetric(vertical: 12),
            ),
            onPressed: () => _showAddContactSheet(context),
          )),
    ]);
  }

  void _showAddContactSheet(BuildContext context) {
    final nameCtrl = TextEditingController();
    final relCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final emailCtrl = TextEditingController();
    final isPrimary = false.obs;

    Get.bottomSheet(
      isScrollControlled: true,
      Container(
        padding: EdgeInsets.fromLTRB(
            20, 16, 20, 16 + MediaQuery.of(context).viewInsets.bottom),
        decoration: const BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.only(
                topLeft: Radius.circular(24), topRight: Radius.circular(24))),
        child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                  color: AppColors.border,
                  borderRadius: BorderRadius.circular(100))),
          const SizedBox(height: 16),
          Text('Add Emergency Contact', style: AppTextStyles.headingMedium),
          const SizedBox(height: 16),
          TextField(
              controller: nameCtrl,
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [_UpperCaseFormatter()],
              decoration: const InputDecoration(
                  labelText: 'Contact Name *', border: OutlineInputBorder())),
          const SizedBox(height: 12),
          TextField(
              controller: relCtrl,
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [_UpperCaseFormatter()],
              decoration: const InputDecoration(
                  labelText: 'Relationship *',
                  hintText: 'e.g. friend, neighbor',
                  border: OutlineInputBorder())),
          const SizedBox(height: 12),
          TextField(
              controller: phoneCtrl,
              decoration: const InputDecoration(
                  labelText: 'Phone *',
                  hintText: '9876543210',
                  counterText: '',
                  border: OutlineInputBorder()),
              keyboardType: TextInputType.phone,
              maxLength: 10,
              // Was the only phone field in the page with no restriction at
              // all — letters and any length went straight to the backend.
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(10),
              ]),
          const SizedBox(height: 12),
          TextField(
              controller: emailCtrl,
              decoration: const InputDecoration(
                  labelText: 'Email', border: OutlineInputBorder()),
              keyboardType: TextInputType.emailAddress),
          const SizedBox(height: 8),
          Obx(() => CheckboxListTile(
              title: const Text('Primary contact'),
              value: isPrimary.value,
              onChanged: (v) => isPrimary.value = v ?? false,
              controlAffinity: ListTileControlAffinity.leading,
              dense: true)),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(
                child: OutlinedButton(
                    onPressed: Get.back, child: const Text('Cancel'))),
            const SizedBox(width: 12),
            Expanded(
                child: ElevatedButton(
              style:
                  ElevatedButton.styleFrom(backgroundColor: AppColors.accent),
              onPressed: () {
                if (nameCtrl.text.trim().isEmpty ||
                    relCtrl.text.trim().isEmpty ||
                    phoneCtrl.text.trim().isEmpty) {
                  Get.snackbar(
                      'Missing', 'Name, relationship and phone are required',
                      backgroundColor: AppColors.warning,
                      colorText: Colors.white,
                      snackPosition: SnackPosition.BOTTOM,
                      margin: const EdgeInsets.all(16));
                  return;
                }
                // Same 10-digit rule the family-member dialog enforces.
                if (phoneCtrl.text.trim().length != 10) {
                  Get.snackbar('Invalid', 'Phone must be 10 digits',
                      backgroundColor: AppColors.warning,
                      colorText: Colors.white,
                      snackPosition: SnackPosition.BOTTOM,
                      margin: const EdgeInsets.all(16));
                  return;
                }
                ctrl.emergencyContacts.add({
                  'contactName': nameCtrl.text.trim(),
                  'relationship': relCtrl.text.trim(),
                  'phone': phoneCtrl.text.trim(),
                  'email': emailCtrl.text.trim().isNotEmpty
                      ? emailCtrl.text.trim()
                      : null,
                  'isPrimary': isPrimary.value,
                });
                Get.back();
              },
              child: const Text('Add', style: TextStyle(color: Colors.white)),
            )),
          ]),
          const SizedBox(height: 8),
        ])),
      ),
    );
  }
}
