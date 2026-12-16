import 'dart:async';
import 'dart:convert';
import 'dart:io' show File;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:geolocator/geolocator.dart';
import 'package:get/get.dart' hide FormData, MultipartFile, Response;
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:shimmer/shimmer.dart';

import '../../../../core/network/api_client.dart';
import '../../../../core/network/api_encryption.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/shared_widgets.dart';
import '../../data/employee_api.dart';
import 'login_page.dart';

// ═══════════════════════════════════════════════════════════════════════════════
// ATTENDANCE — Check In / Out and My Attendance, matched to the web portal
//
// Portal sources: pages/attendance/CheckInOutPage.jsx (+ CheckInCamera.jsx),
// pages/attendance/AttendanceCalendarPage.jsx (+ EmployeeMonthLedger.jsx,
// AttendanceDayCell.jsx, LedgerLegend.jsx, LedgerTable.jsx), api/attendanceApi.js,
// pages/attendance/attendanceDisplay.js.
//
// Same endpoints and the same rules as the portal:
//   GET  /api/v1/attendance/me/today            — MY day (C1); yesterday's open
//                                                 check-in after midnight (D7)
//   POST /api/v1/attendance/punch-in|punch-out  — multipart: part "request"
//                                                 (JSON) + part "photo" (D8)
//   GET  /api/v1/attendance/{id}/photo?which=in|out — my photos of the day
//   GET  /api/v1/attendance/ledger?employeeId&from&to
//   GET  /api/v1/attendance/{employeeId}/monthly-summary?month&year
//   GET  /api/v1/attendance/month-totals/mine?year&month   (BRD §6.5)
// ═══════════════════════════════════════════════════════════════════════════════

// ── Shared helpers (attendanceDisplay.js) ─────────────────────────────────────

/// C6 — a login with no employee record carries a pseudo id from here up (a
/// Client User, a tenant's first admin) or none at all. Same test as the portal.
const int _pseudoIdBase = 1000000000000;
int? _ownEmployeeId(int? id) =>
    (id != null && id > 0 && id < _pseudoIdBase) ? id : null;

const String noEmployeeWords =
    'Your login has no employee record, so there is nothing to check in.';

/// C7 — the longest the app waits for the location before it goes on without.
const Duration locationWait = Duration(seconds: 8);

/// The ledger is an IST day-ledger: dates and times are shown in IST whatever
/// the phone's own time zone is.
DateTime _toIst(DateTime d) =>
    d.toUtc().add(const Duration(hours: 5, minutes: 30));
String todayIst() => DateFormat('yyyy-MM-dd').format(_toIst(DateTime.now()));

/// UTC ISO instant → "09:05 AM" in IST; "—" when absent.
String formatIstTime(dynamic iso) {
  final d = DateTime.tryParse(iso?.toString() ?? '');
  return d == null ? '—' : DateFormat('hh:mm a').format(_toIst(d));
}

/// "8h 05m" from minutes; "—" for none.
String formatMinutes(dynamic mins) {
  final n = mins is num ? mins : num.tryParse(mins?.toString() ?? '');
  if (n == null) return '—';
  final total = n.round().clamp(0, 1 << 31).toInt();
  return '${total ~/ 60}h ${(total % 60).toString().padLeft(2, '0')}m';
}

/// A count of days as a whole number when it is whole ("23", not "23.00").
String? dayCount(dynamic v) {
  if (v == null || v == '') return null;
  final n = v is num ? v : num.tryParse(v.toString());
  if (n == null) return v.toString();
  return n == n.roundToDouble() ? n.toInt().toString() : n.toString();
}

const Map<String, String> _dayStatusLabels = {
  'PRESENT': 'Present',
  'ABSENT': 'Absent',
  'HALF_DAY': 'Half day',
  'PAID_LEAVE': 'Paid leave',
  'UNPAID_LEAVE': 'Unpaid leave',
  'HOLIDAY': 'Holiday',
  'WEEK_OFF': 'Week off',
  'WFH': 'WFH',
  'FIELD_WORK': 'Field work',
  // legacy aliases render like the new names
  'ON_LEAVE': 'Paid leave',
  'WEEKEND': 'Week off',
  'WORK_FROM_HOME': 'WFH',
  'LATE': 'Present',
};
String dayStatusLabel(String? s) => s == null || s.isEmpty
    ? '—'
    : (_dayStatusLabels[s] ?? s.replaceAll('_', ' '));

const Map<String, String> _derivedLabels = {
  'WEEK_OFF': 'Week off',
  'HOLIDAY': 'Holiday',
  'ABSENT': 'Absent',
  'NO_RECORD': 'No record',
  'FUTURE': 'Upcoming',
};
String derivedStatusLabel(String? s) => s == null || s.isEmpty
    ? '—'
    : (_derivedLabels[s] ?? s.replaceAll('_', ' '));

const Map<String, String> _sourceLabels = {
  'CHECK_IN_OUT': 'Check-in/out',
  'MANUAL': 'Manual',
  'EXCEL_IMPORT': 'Excel import',
  'MACHINE_IMPORT': 'Machine import',
  'LEAVE': 'Leave',
  'SYSTEM': 'System',
};
String sourceLabel(String? s) =>
    s == null || s.isEmpty ? '—' : (_sourceLabels[s] ?? s.replaceAll('_', ' '));

const Map<String, String> _anomalyLabels = {
  'ATTENDANCE_BEFORE_JOINING': 'Before joining date',
  'LEAVE_WORK_OVERLAP': 'Worked on a leave day',
  'IMPORT_CONFLICT': 'Import overwrote a recorded day',
};
String anomalyLabel(String? s) => s == null || s.isEmpty
    ? '—'
    : (_anomalyLabels[s] ?? s.replaceAll('_', ' '));

/// One LedgerDayResponse → the row every calendar cell / list row renders
/// (attendanceDisplay.toLedgerRow).
class LedgerDay {
  final String dateIso; // yyyy-MM-dd (IST calendar date)
  final DateTime date;
  final bool recorded;
  final Map<String, dynamic>? day; // the attendance record when recorded
  final String? derivedStatus; // when not recorded
  final List<Map<String, dynamic>> anomalies;

  const LedgerDay({
    required this.dateIso,
    required this.date,
    required this.recorded,
    this.day,
    this.derivedStatus,
    this.anomalies = const [],
  });

  factory LedgerDay.fromJson(Map<String, dynamic> j) {
    final iso = (j['date'] ?? '').toString();
    final rec = j['recorded'] == true;
    final raw = j['day'];
    final list = j['anomalies'];
    return LedgerDay(
      dateIso: iso,
      date: DateTime.tryParse(iso) ?? DateTime.now(),
      recorded: rec,
      day: rec && raw is Map ? Map<String, dynamic>.from(raw) : null,
      derivedStatus:
          rec ? null : ((j['derivedStatus'] ?? 'NO_RECORD').toString()),
      anomalies: list is List
          ? list
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList()
          : const [],
    );
  }

  /// The status the day is finally counted as (effectiveStatus).
  String? get status => recorded ? (day?['status'])?.toString() : derivedStatus;

  String get statusLabel =>
      recorded ? dayStatusLabel(status) : derivedStatusLabel(status);

  bool get isFuture => !recorded && derivedStatus == 'FUTURE';
  bool get isLate => recorded && day?['isLate'] == true;
  bool get isEarly => recorded && day?['isEarlyCheckout'] == true;
  int? get attendanceId {
    final v = day?['attendanceId'];
    return v is int ? v : int.tryParse(v?.toString() ?? '');
  }
}

/// Colours per status — the portal's AttendanceDayCell / LedgerLegend classes.
class LedgerStyle {
  final Color color;
  const LedgerStyle(this.color);

  static Color recorded(String? status) {
    switch (status) {
      case 'PRESENT':
      case 'LATE':
      case 'WFH':
      case 'WORK_FROM_HOME':
      case 'FIELD_WORK':
        return AppColors.success;
      case 'ABSENT':
        return AppColors.danger;
      case 'HALF_DAY':
      case 'UNPAID_LEAVE':
        return AppColors.warning;
      case 'PAID_LEAVE':
      case 'ON_LEAVE':
      case 'HOLIDAY':
        return AppColors.info;
      default: // WEEK_OFF / WEEKEND / anything else
        return AppColors.textTertiary;
    }
  }

  static Color derived(String? status) {
    switch (status) {
      case 'ABSENT':
        return AppColors.danger;
      case 'HOLIDAY':
        return AppColors.info;
      default: // WEEK_OFF / NO_RECORD / FUTURE
        return AppColors.textTertiary;
    }
  }

  static Color of(LedgerDay d) =>
      d.recorded ? recorded(d.status) : derived(d.status);
}

// ═══════════════════════════════════════════════════════════════════════════════
// ATTENDANCE CONTROLLER — today's punch state, the photo, the punch itself
// ═══════════════════════════════════════════════════════════════════════════════
class AttendanceController extends GetxController with WidgetsBindingObserver {
  // Three states, as the portal's CheckInOutPage:
  //   NOT_CHECKED_IN -> CHECKED_IN -> CHECKED_OUT
  static const String statusNotIn = 'NOT_CHECKED_IN';
  static const String statusIn = 'CHECKED_IN';
  static const String statusOut = 'CHECKED_OUT';

  final attendanceStatus = statusNotIn.obs;
  final isCheckedIn = false.obs;
  final checkInTime = Rxn<DateTime>();
  final checkOutTime = Rxn<DateTime>();
  final currentTime = DateTime.now().obs;
  final elapsedSecs = 0.obs;
  final isPunching = false.obs;
  final isLoadingStatus = false.obs;
  final employeeId = Rxn<int>();

  /// True once known: this login has no employee record (C6) — no button.
  final noEmployee = false.obs;

  /// The first read of the day has finished (drives the loading view).
  final loadedOnce = false.obs;

  // The day as the server holds it (GET /me/today).
  final attendanceId = Rxn<int>();
  final attendanceDate = RxnString();
  final hasPhotoIn = false.obs;
  final hasPhotoOut = false.obs;

  /// Today's LEDGER day — what payroll will count (best-effort).
  final todayLedger = Rxn<LedgerDay>();

  /// D8 — the photo taken for the NEXT check-in / check-out (JPEG bytes).
  final photo = Rxn<Uint8List>();
  final isTakingPhoto = false.obs;
  final cameraNote = ''.obs;

  /// The employee's own photos of the day (D10).
  final myPhotoIn = Rxn<Uint8List>();
  final myPhotoOut = Rxn<Uint8List>();
  String _photosKey = '';

  Timer? _clockTimer;
  Timer? _elapsedTimer;
  // Periodic reconcile with the server while checked in, so a punch that the
  // backend holds is never contradicted by stale in-memory state.
  Timer? _resyncTimer;

  /// The portal sends 'WEB'; the ledger counts 'WEB' and 'MOBILE' as the
  /// person's own punch (LedgerTable SELF_SOURCES). The browser build of this
  /// app sends WEB, the phone app MOBILE.
  static String get _punchSource => kIsWeb ? 'WEB' : 'MOBILE';

  final Dio _dio = ApiClient.instance;
  static const _storage = FlutterSecureStorage();

  bool get hasCheckedOut => attendanceStatus.value == statusOut;

  /// D7 — after midnight the open day is yesterday's.
  bool get fromYesterday =>
      attendanceStatus.value == statusIn &&
      (attendanceDate.value ?? '').isNotEmpty &&
      attendanceDate.value!.compareTo(todayIst()) < 0;

  /// A photo is needed for every check-in and check-out (D8).
  bool get needsPhoto => attendanceStatus.value != statusOut;

  /// The portal's banner words.
  String get bannerText {
    switch (attendanceStatus.value) {
      case statusIn:
        return fromYesterday
            ? 'Currently checked in (since yesterday)'
            : 'Currently checked in';
      case statusOut:
        return 'Checked out successfully. Have a great day!';
      default:
        return 'Not checked in yet';
    }
  }

  String get _actionWords =>
      attendanceStatus.value == statusIn ? 'check out' : 'check in';

  String get noteText => photo.value != null
      ? 'Your location is added if you allow location access.'
      : 'Take a photo first, then $_actionWords. Your location is added if '
          'you allow location access.';

  /// This controller is permanent: it outlives logout and sits idle behind the
  /// login screen. Nothing runs from there.
  bool get _signedIn =>
      Get.isRegistered<AuthController>() && AuthController.to.isLoggedIn.value;

  /// Called when a NEW session reuses this permanent instance — nothing of
  /// the previous person may carry over (their employee id above all).
  void resetForNewSession() {
    _elapsedTimer?.cancel();
    employeeId.value = null;
    noEmployee.value = false;
    loadedOnce.value = false;
    attendanceStatus.value = statusNotIn;
    isCheckedIn.value = false;
    checkInTime.value = null;
    checkOutTime.value = null;
    elapsedSecs.value = 0;
    isPunching.value = false;
    attendanceId.value = null;
    attendanceDate.value = null;
    hasPhotoIn.value = false;
    hasPhotoOut.value = false;
    todayLedger.value = null;
    photo.value = null;
    cameraNote.value = '';
    myPhotoIn.value = null;
    myPhotoOut.value = null;
    _photosKey = '';
    fetchTodayStatus();
    // My Attendance must not keep showing the previous person's month either.
    if (Get.isRegistered<MyAttendanceController>()) {
      final my = Get.find<MyAttendanceController>();
      my.activeMonth.value =
          DateTime(DateTime.now().year, DateTime.now().month);
      my.view.value = 'calendar';
      my.load();
    }
  }

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      currentTime.value = DateTime.now();
    });
    _resyncTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      if (_signedIn && attendanceStatus.value == statusIn) fetchTodayStatus();
    });
    fetchTodayStatus();
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    _clockTimer?.cancel();
    _elapsedTimer?.cancel();
    _resyncTimer?.cancel();
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state != AppLifecycleState.resumed) return;
    if (!_signedIn) return;
    // Timers freeze in the background — re-anchor, then reconcile.
    _resyncElapsed();
    fetchTodayStatus();
  }

  // ── Whose attendance ──────────────────────────────────────────────────────
  /// The signed-in person's OWN employee id: stored at login, else the JWT's
  /// claim. A pseudo id (≥ 10^12) or none means "no employee record" (C6).
  ///
  /// The old last resort — the first row of /employees/list — is gone: for an
  /// admin, HR user or supervisor that row is SOMEONE ELSE, and a punch or a
  /// ledger read would have gone to that person. The portal fixed exactly
  /// this (C1, C6).
  Future<int?> resolveEmployeeId() => _resolveEmployeeId();

  Future<int?> _resolveEmployeeId() async {
    if (employeeId.value != null) return employeeId.value;
    final stored = int.tryParse(await _storage.read(key: 'employee_id') ?? '');
    int? id = _ownEmployeeId(stored);
    if (id == null) {
      final token = await _storage.read(key: 'auth_token');
      id = _ownEmployeeId(ApiClient.getEmployeeIdFromToken(token));
    }
    employeeId.value = id;
    noEmployee.value = id == null;
    return id;
  }

  // ── Today's status (GET /me/today — C1) ───────────────────────────────────
  Future<void> fetchTodayStatus() async {
    isLoadingStatus.value = true;
    try {
      final empId = await _resolveEmployeeId();
      if (empId == null) return; // C6 — nothing to check in

      Map<String, dynamic>? record;
      var serverAnswered = false;
      try {
        final res = await _dio.get('/api/v1/attendance/me/today');
        serverAnswered = true;
        final data = res.data is Map ? res.data['data'] : null;
        if (data is Map) record = Map<String, dynamic>.from(data);
      } catch (_) {}

      // "No punch today" and "could not reach the server" are not the same:
      // only a real answer may reset the card.
      if (serverAnswered) {
        _applyRecord(record);
        unawaited(_loadMyPhotos());
      } else {
        _resyncElapsed();
      }
      unawaited(loadTodayLedger());
    } finally {
      isLoadingStatus.value = false;
      loadedOnce.value = true;
    }
  }

  /// Today's ledger day — best-effort; the punch flow never depends on it.
  Future<void> loadTodayLedger() async {
    final empId = employeeId.value;
    if (empId == null) return;
    final today = todayIst();
    try {
      final res = await _dio.get('/api/v1/attendance/ledger',
          queryParameters: {'employeeId': empId, 'from': today, 'to': today});
      final list = res.data is Map ? res.data['data'] : null;
      todayLedger.value = (list is List && list.isNotEmpty && list.first is Map)
          ? LedgerDay.fromJson(Map<String, dynamic>.from(list.first as Map))
          : null;
    } catch (_) {
      todayLedger.value = null;
    }
  }

  void _applyRecord(Map<String, dynamic>? record) {
    _elapsedTimer?.cancel();

    final inRaw = record?['punchInTime'];
    final outRaw = record?['punchOutTime'];
    final pin =
        inRaw == null ? null : DateTime.tryParse(inRaw.toString())?.toLocal();
    final pout =
        outRaw == null ? null : DateTime.tryParse(outRaw.toString())?.toLocal();

    checkInTime.value = pin;
    checkOutTime.value = pout;
    final id = record?['attendanceId'];
    attendanceId.value = id is int ? id : int.tryParse(id?.toString() ?? '');
    attendanceDate.value = record?['attendanceDate']?.toString();
    hasPhotoIn.value = record?['photoIn'] == true;
    hasPhotoOut.value = record?['photoOut'] == true;

    if (pin == null) {
      attendanceStatus.value = statusNotIn;
      isCheckedIn.value = false;
    } else if (pout == null) {
      attendanceStatus.value = statusIn;
      isCheckedIn.value = true;
      // Recompute from punch-in every tick (never increment) — exact even
      // after the phone slept.
      _elapsedTimer =
          Timer.periodic(const Duration(seconds: 1), (_) => _resyncElapsed());
    } else {
      attendanceStatus.value = statusOut;
      isCheckedIn.value = false;
    }
    _resyncElapsed();
  }

  void _resyncElapsed() {
    final pin = checkInTime.value;
    if (pin == null) {
      elapsedSecs.value = 0;
      return;
    }
    final end = checkOutTime.value ?? DateTime.now();
    elapsedSecs.value = end.difference(pin).inSeconds.clamp(0, 86400).toInt();
  }

  /// My own photos of the day (D10) — read when the day says it has them.
  Future<void> _loadMyPhotos() async {
    final id = attendanceId.value;
    final key = '$id-${hasPhotoIn.value}-${hasPhotoOut.value}';
    if (key == _photosKey) return;
    _photosKey = key;
    if (id == null) {
      myPhotoIn.value = null;
      myPhotoOut.value = null;
      return;
    }
    myPhotoIn.value = hasPhotoIn.value ? await fetchPhoto(id, 'in') : null;
    myPhotoOut.value = hasPhotoOut.value ? await fetchPhoto(id, 'out') : null;
  }

  /// A day's check-in ('in') or check-out ('out') photo — never cached.
  static Future<Uint8List?> fetchPhoto(int attendanceId, String which) async {
    try {
      final res = await ApiClient.instance.get(
        '/api/v1/attendance/$attendanceId/photo',
        queryParameters: {'which': which},
        options: Options(responseType: ResponseType.bytes),
      );
      final data = res.data;
      return data is List<int> ? Uint8List.fromList(data) : null;
    } catch (_) {
      return null;
    }
  }

  // ── The photo (D8): the front camera, 1280 px long side, JPEG 0.8 ─────────
  Future<void> takePhoto() async {
    if (isTakingPhoto.value || isPunching.value) return;
    isTakingPhoto.value = true;
    cameraNote.value = '';
    try {
      final shot = await ImagePicker().pickImage(
        source: ImageSource.camera,
        preferredCameraDevice: CameraDevice.front,
        maxWidth: 1280,
        maxHeight: 1280,
        imageQuality: 80,
      );
      if (shot == null) return; // closed without a photo
      final bytes = await shot.readAsBytes();
      // The bytes are held in memory; the camera's temp file is not needed.
      if (!kIsWeb) {
        try {
          await File(shot.path).delete();
        } catch (_) {}
      }
      photo.value = bytes;
    } on PlatformException catch (e) {
      cameraNote.value = (e.code.contains('camera_access_denied') ||
              e.code.contains('permission'))
          ? 'The camera was not allowed — allow it in Settings to '
              '$_actionWords.'
          : 'The camera could not be opened — try again.';
    } catch (_) {
      cameraNote.value = 'The camera could not be opened — try again.';
    } finally {
      isTakingPhoto.value = false;
    }
  }

  Future<void> retakePhoto() async {
    photo.value = null;
    await takePhoto();
  }

  // ── The location (C7): at most 8 seconds in all; never blocks the punch ──
  Future<Map<String, double?>> _location() async {
    const none = <String, double?>{
      'latitude': null,
      'longitude': null,
      'accuracy': null,
    };
    Future<Map<String, double?>> read() async {
      if (!await Geolocator.isLocationServiceEnabled()) return none;
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        return none;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: LocationSettings(accuracy: LocationAccuracy.high),
      );
      return {
        'latitude': pos.latitude,
        'longitude': pos.longitude,
        'accuracy': pos.accuracy,
      };
    }

    try {
      return await read().timeout(locationWait, onTimeout: () => none);
    } catch (_) {
      return none;
    }
  }

  Map<String, dynamic> _punchPayload(int empId, Map<String, double?> place) => {
        'employeeId': empId,
        // Still sent (the request's shape) — the server times a self punch by
        // its OWN clock (D6).
        'punchTime': DateTime.now().toUtc().toIso8601String(),
        'punchSource': _punchSource,
        'latitude': place['latitude'],
        'longitude': place['longitude'],
        'accuracy': place['accuracy'],
      };

  /// One multipart request: part "request" (the JSON, application/json) and
  /// part "photo" — so the photo is kept only if the punch succeeds.
  Future<Response> _postPunch(
      String path, Map<String, dynamic> payload, Uint8List photoBytes) {
    final json = jsonEncode(payload);
    final form = FormData();
    form.files.add(MapEntry(
      'request',
      MultipartFile.fromString(json,
          contentType: DioMediaType('application', 'json')),
    ));
    form.files.add(MapEntry(
      'photo',
      MultipartFile.fromBytes(photoBytes,
          filename: 'photo.jpg', contentType: DioMediaType('image', 'jpeg')),
    ));
    return _dio.post(
      path,
      data: form,
      // When the server's encryption switch is on, "request" is sealed.
      options: Options(extra: {
        ApiEncryption.jsonPartsKey: {'request': json},
      }),
    );
  }

  Future<void> checkIn() => _punch(isOut: false);
  Future<void> checkOut() => _punch(isOut: true);

  Future<void> _punch({required bool isOut}) async {
    if (isPunching.value) return;
    final shot = photo.value;
    if (shot == null) return; // the button is disabled until a photo is taken
    isPunching.value = true;
    try {
      final empId = await _resolveEmployeeId();
      if (empId == null) return;
      final place = await _location();
      final res = await _postPunch(
          isOut
              ? '/api/v1/attendance/punch-out'
              : '/api/v1/attendance/punch-in',
          _punchPayload(empId, place),
          shot);

      // The day as the server answered it — applied first, so a re-read that
      // fails can't put the card back to "not checked in".
      final data = res.data is Map ? res.data['data'] : null;
      final day =
          data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
      final nowIso = DateTime.now().toUtc().toIso8601String();
      day['punchInTime'] ??=
          checkInTime.value?.toUtc().toIso8601String() ?? nowIso;
      if (isOut) day['punchOutTime'] ??= nowIso;
      _applyRecord(day);

      final at = isOut ? checkOutTime.value : checkInTime.value;
      Get.snackbar(
        isOut ? 'Checked Out' : 'Checked In',
        '${isOut ? 'Checked out' : 'Checked in'} at '
        '${at == null ? '--:--' : DateFormat('hh:mm a').format(at)}',
        backgroundColor: isOut ? AppColors.info : AppColors.success,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        margin: const EdgeInsets.all(16),
      );
      if (!isOut && place['latitude'] == null) {
        Get.snackbar('No location', 'Checked in without your location.',
            backgroundColor: AppColors.warning,
            colorText: Colors.white,
            snackPosition: SnackPosition.BOTTOM,
            margin: const EdgeInsets.all(16));
      }
      photo.value = null; // the next punch needs a new photo
      await fetchTodayStatus(); // authoritative times, photos and ledger
    } on DioException catch (e) {
      // C2 — the server's own words; a generic line only when there are none.
      final d = e.response?.data;
      final words = d is Map ? d['message']?.toString() : null;
      Get.snackbar(
        isOut ? 'Check-out failed' : 'Check-in failed',
        (words != null && words.trim().isNotEmpty)
            ? words
            : (isOut
                ? 'Check-out failed. Please try again.'
                : 'Check-in failed. Please try again.'),
        backgroundColor: AppColors.danger,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        duration: const Duration(seconds: 5),
        margin: const EdgeInsets.all(16),
      );
    } finally {
      isPunching.value = false;
    }
  }

  // ── Display ───────────────────────────────────────────────────────────────
  String get elapsedFormatted {
    final h = (elapsedSecs.value ~/ 3600).toString().padLeft(2, '0');
    final m = ((elapsedSecs.value % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (elapsedSecs.value % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  String _fmtPrecise(DateTime? dt) =>
      dt == null ? '--:--:--' : DateFormat('hh:mm:ss a').format(dt);

  String get checkInDisplay => checkInTime.value == null
      ? '--:--'
      : DateFormat('hh:mm a').format(checkInTime.value!);
  String get checkOutDisplay => checkOutTime.value == null
      ? '--:--'
      : DateFormat('hh:mm a').format(checkOutTime.value!);
  String get checkInPrecise => _fmtPrecise(checkInTime.value);
  String get checkOutPrecise => _fmtPrecise(checkOutTime.value);

  String get durationLabel => hasCheckedOut
      ? 'Worked: $elapsedFormatted'
      : 'Working hours today: $elapsedFormatted';
}

// ═══════════════════════════════════════════════════════════════════════════════
// MY ATTENDANCE CONTROLLER — one month of MY ledger (EmployeeMonthLedger)
// ═══════════════════════════════════════════════════════════════════════════════
class MyAttendanceController extends GetxController {
  final _api = EmployeeApi();
  final Dio _dio = ApiClient.instance;

  final loading = false.obs;
  final summaryLoading = false.obs;
  final error = ''.obs;
  final noEmployee = false.obs;
  final ledger = <LedgerDay>[].obs;
  final summary = Rxn<Map<String, dynamic>>();
  final monthTotals = <Map<String, dynamic>>[].obs;

  /// 'calendar' or 'list' — the portal's Calendar / Day list toggle.
  final view = 'calendar'.obs;

  final activeMonth = DateTime(DateTime.now().year, DateTime.now().month).obs;

  /// The portal's MAX_HISTORY_MONTHS — 12 months back, never ahead.
  static const int maxHistoryMonths = 12;

  int get year => activeMonth.value.year;
  int get month => activeMonth.value.month;
  DateTime get _thisMonth =>
      DateTime(DateTime.now().year, DateTime.now().month);
  bool get canGoNext => activeMonth.value.isBefore(_thisMonth);
  bool get canGoPrev => !DateTime(year, month - 1)
      .isBefore(DateTime(_thisMonth.year, _thisMonth.month - maxHistoryMonths));

  int _loadSeq = 0;

  @override
  void onInit() {
    super.onInit();
    load();
  }

  void nextMonth() {
    if (!canGoNext) return;
    activeMonth.value = DateTime(year, month + 1);
    load();
  }

  void prevMonth() {
    if (!canGoPrev) return;
    activeMonth.value = DateTime(year, month - 1);
    load();
  }

  Future<void> load() async {
    final seq = ++_loadSeq;
    loading.value = true;
    summaryLoading.value = true;
    error.value = '';

    int? empId;
    if (Get.isRegistered<AttendanceController>()) {
      empId = await Get.find<AttendanceController>().resolveEmployeeId();
    }
    if (seq != _loadSeq) return;
    noEmployee.value = empId == null;
    if (empId == null) {
      ledger.clear();
      summary.value = null;
      monthTotals.clear();
      loading.value = false;
      summaryLoading.value = false;
      return;
    }

    final from = DateFormat('yyyy-MM-dd').format(DateTime(year, month, 1));
    final to = DateFormat('yyyy-MM-dd').format(DateTime(year, month + 1, 0));
    final y = year, m = month;

    // The three reads run together; each fails on its own.
    await Future.wait([
      () async {
        try {
          final rows = await _api.getAttendanceLedger(
              employeeId: empId!, from: from, to: to);
          if (seq != _loadSeq) return;
          ledger.assignAll(rows
              .whereType<Map>()
              .map((e) => LedgerDay.fromJson(Map<String, dynamic>.from(e))));
        } on DioException catch (e) {
          if (seq != _loadSeq) return;
          ledger.clear();
          final d = e.response?.data;
          error.value = (d is Map ? d['message']?.toString() : null) ??
              'Could not load the attendance ledger.';
        } catch (_) {
          if (seq != _loadSeq) return;
          ledger.clear();
          error.value = 'Could not load the attendance ledger.';
        } finally {
          if (seq == _loadSeq) loading.value = false;
        }
      }(),
      () async {
        try {
          final s = await _api.getMonthlySummary(empId!, m, y);
          if (seq != _loadSeq) return;
          summary.value = s.isEmpty ? null : s;
        } catch (_) {
          if (seq == _loadSeq) summary.value = null;
        } finally {
          if (seq == _loadSeq) summaryLoading.value = false;
        }
      }(),
      () async {
        // BRD §6.5 — a month given as monthly totals (one line per branch)
        try {
          final res = await _dio.get('/api/v1/attendance/month-totals/mine',
              queryParameters: {'year': y, 'month': m});
          if (seq != _loadSeq) return;
          final list = res.data is Map ? res.data['data'] : null;
          monthTotals.assignAll(list is List
              ? list.whereType<Map>().map((e) => Map<String, dynamic>.from(e))
              : const <Map<String, dynamic>>[]);
        } catch (_) {
          if (seq == _loadSeq) monthTotals.clear();
        }
      }(),
    ]);
  }

  /// The day list hides upcoming days (nothing to show).
  List<LedgerDay> get listRows =>
      ledger.where((r) => r.recorded || r.derivedStatus != 'FUTURE').toList();

  /// Counts over the ledger — the fallback when the summary is unavailable.
  Map<String, int> get _fallback {
    final c = {
      'present': 0,
      'absent': 0,
      'late': 0,
      'leave': 0,
      'halfDay': 0,
      'otMinutes': 0
    };
    for (final r in ledger) {
      final s = r.status;
      if (r.recorded &&
          (s == 'PRESENT' ||
              s == 'WFH' ||
              s == 'FIELD_WORK' ||
              s == 'LATE' ||
              s == 'WORK_FROM_HOME')) {
        c['present'] = c['present']! + 1;
      }
      if (s == 'ABSENT') c['absent'] = c['absent']! + 1;
      if (r.recorded && s == 'HALF_DAY') c['halfDay'] = c['halfDay']! + 1;
      if (r.recorded &&
          (s == 'PAID_LEAVE' || s == 'UNPAID_LEAVE' || s == 'ON_LEAVE')) {
        c['leave'] = c['leave']! + 1;
      }
      if (r.isLate) c['late'] = c['late']! + 1;
      final ot = r.day?['overtimeMinutes'];
      if (ot is num) c['otMinutes'] = c['otMinutes']! + ot.round();
    }
    return c;
  }

  /// The summary strip: the server's monthly summary first, ledger counts as
  /// the fallback — exactly the portal's order.
  Map<String, String> get counts {
    final s = summary.value;
    final f = _fallback;
    if (s != null) {
      String n(String k) => dayCount(s[k] ?? 0) ?? '0';
      return {
        'present': n('presentDays'),
        'absent': n('absentDays'),
        'late': n('lateDays'),
        'leave': n('leavesTaken'),
        'halfDay': n('halfDays'),
        'ot': s['overtimeHours'] != null
            ? '${dayCount(s['overtimeHours'])} h'
            : formatMinutes(f['otMinutes']),
        'payable': dayCount(s['payableDays']) ?? dayCount(s['paidDays']) ?? '—',
        'lop': dayCount(s['lopDays']) ?? '—',
      };
    }
    return {
      'present': '${f['present']}',
      'absent': '${f['absent']}',
      'late': '${f['late']}',
      'leave': '${f['leave']}',
      'halfDay': '${f['halfDay']}',
      'ot': formatMinutes(f['otMinutes']),
    };
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// ATTENDANCE PAGE — two tabs: My Attendance | Check In / Out
// ═══════════════════════════════════════════════════════════════════════════════
class AttendancePage extends StatelessWidget {
  const AttendancePage({super.key});

  @override
  Widget build(BuildContext context) {
    final ctrl = Get.find<AttendanceController>();
    final t = ThemeController.to;
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: t.bg,
        appBar: SharedAppBar(
          title: 'Attendance',
          subtitle: DateFormat('EEEE, d MMMM yyyy').format(DateTime.now()),
          bottom: TabBar(
            labelColor: AppColors.accent,
            unselectedLabelColor: t.textSec,
            indicatorColor: AppColors.accent,
            indicatorWeight: 2.5,
            labelStyle: AppTextStyles.buttonMedium,
            unselectedLabelStyle: AppTextStyles.buttonMedium,
            tabs: const [
              Tab(text: 'My Attendance'),
              Tab(text: 'Check In / Out'),
            ],
          ),
        ),
        body: TabBarView(children: [
          const _MyAttendanceTab(),
          _CheckInOutTab(ctrl: ctrl),
        ]),
      ),
    );
  }
}

// ── Small shared pieces ────────────────────────────────────────────────────────
BoxDecoration _card(ThemeController t) => BoxDecoration(
    color: t.surface,
    borderRadius: BorderRadius.circular(AppRadius.lg),
    border: Border.all(color: t.border),
    boxShadow: t.cardShadow);

Widget _chip(String text, Color color) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
          color: color.withOpacity(0.12),
          borderRadius: BorderRadius.circular(AppRadius.full)),
      child: Text(text,
          style: AppTextStyles.caption.copyWith(
              color: color, fontWeight: FontWeight.w700, fontSize: 11)),
    );

/// A photo, full screen, pinch to zoom.
void showAttendancePhoto(Uint8List bytes, String title) {
  Get.dialog(Dialog(
    backgroundColor: Colors.black,
    insetPadding: const EdgeInsets.all(12),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 4, 0),
        child: Row(children: [
          Expanded(
              child: Text(title,
                  style: const TextStyle(
                      color: Colors.white, fontWeight: FontWeight.w600))),
          IconButton(
              onPressed: () => Get.back(),
              icon: const Icon(Icons.close_rounded, color: Colors.white)),
        ]),
      ),
      Flexible(
        child: InteractiveViewer(
            maxScale: 4, child: Image.memory(bytes, fit: BoxFit.contain)),
      ),
      const SizedBox(height: 12),
    ]),
  ));
}

/// Read a day's photo when asked for, then show it.
Future<void> openDayPhoto(int attendanceId, String which, String title) async {
  final bytes = await AttendanceController.fetchPhoto(attendanceId, which);
  if (bytes == null) {
    Get.snackbar(
        'Photo',
        'The photo could not be opened — it may no longer be kept '
            '(photos are kept for 12 months).',
        backgroundColor: AppColors.danger,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        margin: const EdgeInsets.all(16));
    return;
  }
  showAttendancePhoto(bytes, title);
}

/// The place of a check-in / check-out, with a copy button.
void showPunchPlace(dynamic lat, dynamic lng, String title) {
  final t = ThemeController.to;
  final text = '$lat, $lng';
  Get.bottomSheet(Container(
    padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
    decoration: BoxDecoration(
        color: t.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24))),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      Text(title,
          style: AppTextStyles.headingSmall.copyWith(color: t.textPrimary)),
      const SizedBox(height: 12),
      SelectableText(text,
          style: AppTextStyles.bodyMedium.copyWith(color: t.textPrimary)),
      const SizedBox(height: 12),
      TextButton.icon(
        onPressed: () {
          Clipboard.setData(ClipboardData(text: text));
          Get.back();
          Get.snackbar('Copied', 'Paste it into Google Maps to see the place.',
              snackPosition: SnackPosition.BOTTOM,
              margin: const EdgeInsets.all(16));
        },
        icon: const Icon(Icons.copy_rounded, size: 18),
        label: const Text('Copy location'),
      ),
    ]),
  ));
}

// ═══════════════════════════════════════════════════════════════════════════════
// CHECK IN / OUT TAB — CheckInOutPage
// ═══════════════════════════════════════════════════════════════════════════════
class _CheckInOutTab extends StatelessWidget {
  final AttendanceController ctrl;
  const _CheckInOutTab({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    return Obx(() {
      // C6 — no employee record: nothing to check in, no button.
      if (ctrl.noEmployee.value) {
        return Padding(
          padding: const EdgeInsets.all(16),
          child: Align(
            alignment: Alignment.topCenter,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(20),
              decoration: _card(t),
              child: Text(noEmployeeWords,
                  textAlign: TextAlign.center,
                  style: AppTextStyles.bodyMedium.copyWith(color: t.textSec)),
            ),
          ),
        );
      }
      if (!ctrl.loadedOnce.value) {
        return Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const CircularProgressIndicator(strokeWidth: 2.5),
            const SizedBox(height: 12),
            Text("Loading today's status…",
                style: AppTextStyles.caption.copyWith(color: t.textSec)),
          ]),
        );
      }
      return RefreshIndicator(
        onRefresh: ctrl.fetchTodayStatus,
        color: AppColors.accent,
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics()),
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            _ClockCard(ctrl: ctrl),
            const SizedBox(height: 12),
            _StatusBanner(ctrl: ctrl),
            _TodayLedgerCard(ctrl: ctrl),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                  child: _TimeTile(
                      label: 'Check In',
                      time: ctrl.checkInPrecise,
                      icon: Icons.login_rounded,
                      color: AppColors.success,
                      active: ctrl.checkInTime.value != null,
                      t: t)),
              const SizedBox(width: 12),
              Expanded(
                  child: _TimeTile(
                      label: 'Check Out',
                      time: ctrl.checkOutPrecise,
                      icon: Icons.logout_rounded,
                      color: AppColors.danger,
                      active: ctrl.checkOutTime.value != null,
                      t: t)),
            ]),
            _MyPhotosRow(ctrl: ctrl),
            if (ctrl.needsPhoto) ...[
              const SizedBox(height: 16),
              _CameraStep(ctrl: ctrl),
            ],
            const SizedBox(height: 16),
            _CheckButton(ctrl: ctrl),
            if (ctrl.needsPhoto) ...[
              const SizedBox(height: 10),
              Text(ctrl.noteText,
                  textAlign: TextAlign.center,
                  style: AppTextStyles.caption.copyWith(color: t.textTert)),
            ],
            const SizedBox(height: 24),
          ]),
        ),
      );
    });
  }
}

class _ClockCard extends StatelessWidget {
  final AttendanceController ctrl;
  const _ClockCard({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final now = ctrl.currentTime.value;
      final chk = ctrl.isCheckedIn.value;
      final done = ctrl.hasCheckedOut;
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: chk
                ? const [Color(0xFF065F46), Color(0xFF059669)]
                : done
                    ? const [Color(0xFF1E3A5F), Color(0xFF0E7490)]
                    : const [Color(0xFF1E293B), Color(0xFF312E81)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(24),
          boxShadow: [
            BoxShadow(
                color: (chk ? AppColors.success : AppColors.primary)
                    .withOpacity(0.3),
                blurRadius: 20,
                offset: const Offset(0, 8))
          ],
        ),
        child: Column(children: [
          // Live date + clock
          Text(DateFormat('EEEE, d MMMM yyyy').format(now),
              style: TextStyle(
                  color: Colors.white.withOpacity(0.7), fontSize: 13)),
          const SizedBox(height: 10),
          Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(DateFormat('hh:mm').format(now),
                    style: const TextStyle(
                        fontSize: 60,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                        letterSpacing: -2,
                        height: 1)),
                const SizedBox(width: 4),
                Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(DateFormat('ss').format(now),
                              style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white.withOpacity(0.6))),
                          Text(DateFormat('a').format(now),
                              style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white60)),
                        ])),
              ]),
          // The live working-hours counter while checked in; the day's total
          // stays after check-out.
          if (chk || done) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(12)),
              child: Text(ctrl.durationLabel,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      fontFamily: 'monospace',
                      letterSpacing: 1)),
            ),
          ],
        ]),
      );
    });
  }
}

/// The status banner — the portal's own words.
class _StatusBanner extends StatelessWidget {
  final AttendanceController ctrl;
  const _StatusBanner({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final s = ctrl.attendanceStatus.value;
      final color = s == AttendanceController.statusIn
          ? AppColors.success
          : s == AttendanceController.statusOut
              ? AppColors.info
              : AppColors.textTertiary;
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
            color: color.withOpacity(0.1),
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: color.withOpacity(0.3))),
        child: Row(children: [
          Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(ctrl.bannerText,
                style: AppTextStyles.bodySmall
                    .copyWith(color: color, fontWeight: FontWeight.w600)),
          ),
        ]),
      );
    });
  }
}

/// Today's ledger — what payroll will count for today.
class _TodayLedgerCard extends StatelessWidget {
  final AttendanceController ctrl;
  const _TodayLedgerCard({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    return Obx(() {
      final d = ctrl.todayLedger.value;
      if (d == null) return const SizedBox.shrink();
      final Widget value;
      if (d.recorded) {
        value = Wrap(spacing: 6, runSpacing: 6, children: [
          _chip(dayStatusLabel(d.status ?? 'PRESENT'),
              LedgerStyle.recorded(d.status ?? 'PRESENT')),
          if ((d.day?['source'] ?? '').toString().isNotEmpty)
            _chip(sourceLabel(d.day!['source'].toString()), AppColors.accent),
          if (d.isLate) _chip('Late', AppColors.warning),
          if (d.day?['workingMinutes'] != null)
            Text('${formatMinutes(d.day!['workingMinutes'])} worked',
                style: AppTextStyles.caption.copyWith(color: t.textSec)),
        ]);
      } else {
        final off =
            d.derivedStatus == 'WEEK_OFF' || d.derivedStatus == 'HOLIDAY';
        value = Text(
            off
                ? 'Today is a ${derivedStatusLabel(d.derivedStatus).toLowerCase()}'
                    ' — you can still check in if you are working.'
                : 'Nothing recorded yet — the day counts as absent until you '
                    'check in.',
            style: AppTextStyles.caption.copyWith(color: t.textSec));
      }
      return Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(14),
        decoration: _card(t),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text("Today's ledger",
              style: AppTextStyles.label.copyWith(color: t.textTert)),
          const SizedBox(height: 8),
          value,
        ]),
      );
    });
  }
}

/// My photos of the day (D10).
class _MyPhotosRow extends StatelessWidget {
  final AttendanceController ctrl;
  const _MyPhotosRow({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    return Obx(() {
      final pin = ctrl.myPhotoIn.value, pout = ctrl.myPhotoOut.value;
      if (pin == null && pout == null) return const SizedBox.shrink();
      Widget thumb(Uint8List b, String label) => Expanded(
            child: GestureDetector(
              onTap: () => showAttendancePhoto(b, 'Taken at your $label'),
              child: Column(children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  child: AspectRatio(
                      aspectRatio: 3 / 4,
                      child:
                          Image.memory(b, fit: BoxFit.cover, cacheWidth: 400)),
                ),
                const SizedBox(height: 6),
                Text(label,
                    style: AppTextStyles.caption.copyWith(color: t.textSec)),
              ]),
            ),
          );
      return Container(
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(12),
        decoration: _card(t),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Your photos today',
              style: AppTextStyles.label.copyWith(color: t.textTert)),
          const SizedBox(height: 10),
          Row(children: [
            if (pin != null) thumb(pin, 'check-in'),
            if (pin != null && pout != null) const SizedBox(width: 12),
            if (pout != null) thumb(pout, 'check-out'),
            if (pin == null || pout == null) const Spacer(),
          ]),
        ]),
      );
    });
  }
}

/// The camera step (CheckInCamera): taken first, then the button.
class _CameraStep extends StatelessWidget {
  final AttendanceController ctrl;
  const _CameraStep({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    return Obx(() {
      final shot = ctrl.photo.value;
      final busy = ctrl.isTakingPhoto.value || ctrl.isPunching.value;
      final words = ctrl.attendanceStatus.value == AttendanceController.statusIn
          ? 'check out'
          : 'check in';
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: _card(t),
        child: Column(children: [
          if (ctrl.cameraNote.value.isNotEmpty) ...[
            Text(ctrl.cameraNote.value,
                textAlign: TextAlign.center,
                style: AppTextStyles.caption.copyWith(color: AppColors.danger)),
            const SizedBox(height: 8),
          ],
          if (shot == null)
            SizedBox(
              width: double.infinity,
              height: 48,
              child: OutlinedButton.icon(
                onPressed: busy ? null : ctrl.takePhoto,
                icon: ctrl.isTakingPhoto.value
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.photo_camera_front_rounded),
                label: Text('Take photo to $words'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.accent,
                  side: const BorderSide(color: AppColors.accent),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.md)),
                ),
              ),
            )
          else ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.md),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: Image.memory(shot, fit: BoxFit.contain),
              ),
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: busy ? null : ctrl.retakePhoto,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Retake'),
            ),
          ],
        ]),
      );
    });
  }
}

class _CheckButton extends StatelessWidget {
  final AttendanceController ctrl;
  const _CheckButton({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final chk = ctrl.isCheckedIn.value;
      final done = ctrl.hasCheckedOut;
      final punching = ctrl.isPunching.value;
      final waitingForPhoto = ctrl.needsPhoto && ctrl.photo.value == null;

      // Closed day → disabled (no second check-in); no photo yet → disabled.
      final VoidCallback? action = (punching || done || waitingForPhoto)
          ? null
          : (chk ? ctrl.checkOut : ctrl.checkIn);

      final colors = done || waitingForPhoto
          ? const [Color(0xFF94A3B8), Color(0xFF64748B)]
          : chk
              ? const [Color(0xFFDC2626), Color(0xFFB91C1C)]
              : const [Color(0xFF059669), Color(0xFF047857)];
      final glow = done || waitingForPhoto
          ? AppColors.textTertiary
          : chk
              ? AppColors.danger
              : AppColors.success;
      final icon = done
          ? Icons.check_circle_rounded
          : chk
              ? Icons.logout_rounded
              : Icons.login_rounded;
      final label = done ? 'Checked Out ✓' : (chk ? 'Check Out' : 'Check In');

      return GestureDetector(
        onTap: action,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          width: double.infinity,
          height: 58,
          decoration: BoxDecoration(
            gradient: LinearGradient(colors: colors),
            borderRadius: BorderRadius.circular(16),
            boxShadow: [
              BoxShadow(
                  color: glow.withOpacity(done ? 0.18 : 0.35),
                  blurRadius: 16,
                  offset: const Offset(0, 6))
            ],
          ),
          child: punching
              ? const Center(
                  child: SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          valueColor: AlwaysStoppedAnimation(Colors.white))))
              : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(icon, color: Colors.white, size: 22),
                  const SizedBox(width: 10),
                  Text(label,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.3)),
                ]),
        ),
      );
    });
  }
}

class _TimeTile extends StatelessWidget {
  final String label, time;
  final IconData icon;
  final Color color;
  final bool active;
  final ThemeController t;
  const _TimeTile(
      {required this.label,
      required this.time,
      required this.icon,
      required this.color,
      required this.active,
      required this.t});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: active ? color.withOpacity(0.06) : t.surfaceVar,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border:
              Border.all(color: active ? color.withOpacity(0.25) : t.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, color: active ? color : t.textTert, size: 16),
          const SizedBox(width: 6),
          Text(label,
              style: AppTextStyles.caption
                  .copyWith(color: active ? color : t.textTert)),
        ]),
        const SizedBox(height: 8),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(time,
              maxLines: 1,
              style: AppTextStyles.numericMedium
                  .copyWith(color: active ? color : t.textTert, fontSize: 18)),
        ),
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// MY ATTENDANCE TAB — AttendanceCalendarPage / EmployeeMonthLedger
// ═══════════════════════════════════════════════════════════════════════════════
class _MyAttendanceTab extends StatelessWidget {
  const _MyAttendanceTab();

  @override
  Widget build(BuildContext context) {
    final ctrl = Get.isRegistered<MyAttendanceController>()
        ? Get.find<MyAttendanceController>()
        : Get.put(MyAttendanceController());
    final t = ThemeController.to;

    return Obx(() {
      if (ctrl.noEmployee.value) {
        return Padding(
          padding: const EdgeInsets.all(16),
          child: Align(
            alignment: Alignment.topCenter,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(24),
              decoration: _card(t),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Text('📅', style: TextStyle(fontSize: 36)),
                const SizedBox(height: 8),
                Text('No employee record linked to this account',
                    textAlign: TextAlign.center,
                    style: AppTextStyles.headingSmall
                        .copyWith(color: t.textPrimary)),
                const SizedBox(height: 6),
                Text(
                    'Your attendance ledger appears here once your login is '
                    'linked to an employee.',
                    textAlign: TextAlign.center,
                    style: AppTextStyles.caption.copyWith(color: t.textSec)),
              ]),
            ),
          ),
        );
      }
      return RefreshIndicator(
        onRefresh: ctrl.load,
        color: AppColors.accent,
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics()),
          padding: const EdgeInsets.all(16),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _MonthBar(ctrl: ctrl),
            const SizedBox(height: 12),
            if (ctrl.loading.value)
              Shimmer.fromColors(
                baseColor: t.surface,
                highlightColor: t.surfaceVar,
                child: Container(
                    height: 320,
                    decoration: BoxDecoration(
                        color: t.surface,
                        borderRadius: BorderRadius.circular(AppRadius.lg))),
              )
            else if (ctrl.error.value.isNotEmpty && ctrl.ledger.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(20),
                decoration: _card(t),
                child: Column(children: [
                  Text(ctrl.error.value,
                      textAlign: TextAlign.center,
                      style: AppTextStyles.bodySmall
                          .copyWith(color: AppColors.danger)),
                  const SizedBox(height: 10),
                  OutlinedButton(
                      onPressed: ctrl.load, child: const Text('Retry')),
                ]),
              )
            else if (ctrl.view.value == 'calendar')
              _LedgerCalendar(ctrl: ctrl)
            else
              _DayList(ctrl: ctrl),
            const SizedBox(height: 12),
            const _LedgerLegend(),
            if (!ctrl.loading.value) ...[
              const SizedBox(height: 12),
              _SummaryStrip(ctrl: ctrl),
            ],
            if (ctrl.monthTotals.isNotEmpty) ...[
              const SizedBox(height: 12),
              _MonthTotalsCard(ctrl: ctrl),
            ],
            const SizedBox(height: 24),
          ]),
        ),
      );
    });
  }
}

class _MonthBar extends StatelessWidget {
  final MyAttendanceController ctrl;
  const _MonthBar({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    Widget nav(IconData icon, bool enabled, VoidCallback onTap) => IconButton(
          onPressed: enabled ? onTap : null,
          icon: Icon(icon,
              size: 26,
              color: enabled ? t.textPrimary : t.textTert.withOpacity(0.4)),
          splashRadius: 22,
        );
    Widget toggle(String value, String label) {
      final on = ctrl.view.value == value;
      return Expanded(
        child: GestureDetector(
          onTap: () => ctrl.view.value = value,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
                color: on ? AppColors.accent : Colors.transparent,
                borderRadius: BorderRadius.circular(AppRadius.md)),
            child: Text(label,
                textAlign: TextAlign.center,
                style: AppTextStyles.buttonMedium.copyWith(
                    fontSize: 13, color: on ? Colors.white : t.textSec)),
          ),
        ),
      );
    }

    return Obx(() => Container(
          padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
          decoration: _card(t),
          child: Column(children: [
            Row(children: [
              nav(Icons.chevron_left_rounded, ctrl.canGoPrev, ctrl.prevMonth),
              Expanded(
                child: Text(
                    DateFormat('MMMM yyyy').format(ctrl.activeMonth.value),
                    textAlign: TextAlign.center,
                    style: AppTextStyles.headingSmall
                        .copyWith(color: t.textPrimary)),
              ),
              nav(Icons.chevron_right_rounded, ctrl.canGoNext, ctrl.nextMonth),
            ]),
            Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                  color: t.surfaceVar,
                  borderRadius: BorderRadius.circular(AppRadius.md)),
              child: Row(children: [
                toggle('calendar', 'Calendar'),
                toggle('list', 'Day list'),
              ]),
            ),
          ]),
        ));
  }
}

/// The month calendar — Monday first, today marked (X-10).
class _LedgerCalendar extends StatelessWidget {
  final MyAttendanceController ctrl;
  const _LedgerCalendar({required this.ctrl});

  static const _headers = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final byDate = <String, LedgerDay>{
      for (final d in ctrl.ledger)
        if (d.dateIso.isNotEmpty) d.dateIso: d
    };
    final y = ctrl.year, m = ctrl.month;
    final days = DateTime(y, m + 1, 0).day;
    final leading = DateTime(y, m, 1).weekday - 1; // Monday = 0
    final today = todayIst();

    final cells = <Widget>[
      for (var i = 0; i < leading; i++) const SizedBox.shrink(),
      for (var d = 1; d <= days; d++)
        () {
          final iso = DateFormat('yyyy-MM-dd').format(DateTime(y, m, d));
          return _DayCell(day: d, entry: byDate[iso], isToday: iso == today);
        }(),
    ];

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: _card(t),
      child: Column(children: [
        Row(
            children: _headers
                .map((h) => Expanded(
                    child: Center(
                        child: Text(h,
                            style: AppTextStyles.caption.copyWith(
                                color: t.textTert,
                                fontSize: 11,
                                fontWeight: FontWeight.w600)))))
                .toList()),
        const SizedBox(height: 8),
        GridView.count(
          crossAxisCount: 7,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 5,
          crossAxisSpacing: 5,
          childAspectRatio: 0.78,
          children: cells,
        ),
      ]),
    );
  }
}

/// One day: recorded = solid tint; derived = dashed outline; L / E / ! marks.
class _DayCell extends StatelessWidget {
  final int day;
  final LedgerDay? entry;
  final bool isToday;
  const _DayCell(
      {required this.day, required this.entry, required this.isToday});

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final e = entry;
    final recorded = e?.recorded == true;
    final future = e == null ? false : e.isFuture;
    final color = e == null ? t.textTert : LedgerStyle.of(e);
    final label = e == null || future ? null : e.statusLabel;
    final anomalies = e?.anomalies.length ?? 0;

    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        Text('$day',
            style: TextStyle(
                fontSize: 13,
                fontWeight: isToday ? FontWeight.w800 : FontWeight.w600,
                color: future
                    ? t.textTert.withOpacity(0.5)
                    : (recorded ? color : t.textSec))),
        if (label != null)
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(label,
                maxLines: 1,
                style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w600,
                    color: recorded ? color : color.withOpacity(0.85))),
          ),
        if (e != null && (e.isLate || e.isEarly || anomalies > 0))
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            if (e.isLate) _mark('L', AppColors.warning),
            if (e.isEarly) _mark('E', AppColors.warning),
            if (anomalies > 0) _mark('!', AppColors.danger),
          ]),
      ]),
    );

    final Widget cell = recorded
        ? Container(
            decoration: BoxDecoration(
              color: color.withOpacity(0.14),
              borderRadius: BorderRadius.circular(9),
              border: Border.all(
                  color: isToday ? AppColors.accent : color.withOpacity(0.6),
                  width: isToday ? 2 : 1),
            ),
            child: content,
          )
        : CustomPaint(
            painter: _DashedBorder(
                color: isToday
                    ? AppColors.accent
                    : (future ? t.border : color.withOpacity(0.7)),
                width: isToday ? 2 : 1),
            child: content,
          );

    return GestureDetector(
      onTap: recorded ? () => showLedgerDaySheet(e!) : null,
      child: cell,
    );
  }

  static Widget _mark(String s, Color c) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1),
        child: Text(s,
            style:
                TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: c)),
      );
}

/// A dashed rounded outline — the portal's "derived day" look.
class _DashedBorder extends CustomPainter {
  final Color color;
  final double width;
  const _DashedBorder({required this.color, this.width = 1});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = width
      ..style = PaintingStyle.stroke;
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(
          Offset.zero & size, const Radius.circular(9)));
    for (final metric in path.computeMetrics()) {
      var d = 0.0;
      while (d < metric.length) {
        canvas.drawPath(metric.extractPath(d, d + 4), paint);
        d += 7;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorder old) =>
      old.color != color || old.width != width;
}

/// The day list (LedgerTable): date → status → source → first in / last out
/// (with photo and place marks) → worked → OT → flags → anomalies.
class _DayList extends StatelessWidget {
  final MyAttendanceController ctrl;
  const _DayList({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final rows = ctrl.listRows.reversed.toList(); // newest first on a phone
    if (rows.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(20),
        decoration: _card(t),
        child: Text('No ledger days for this month.',
            textAlign: TextAlign.center,
            style: AppTextStyles.bodySmall.copyWith(color: t.textSec)),
      );
    }
    return Column(children: [
      for (final r in rows) ...[
        _DayRow(row: r),
        const SizedBox(height: 8),
      ]
    ]);
  }
}

/// Punches made by the person themself (web, phone app): a photo and a place
/// are expected — "No photo" / "No location" when missing.
const _selfSources = {'WEB', 'MOBILE'};

class _DayRow extends StatelessWidget {
  final LedgerDay row;
  const _DayRow({required this.row});

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final d = row.day;
    final color = LedgerStyle.of(row);

    Widget punch(String which) {
      final isIn = which == 'in';
      final time = isIn ? (d?['punchInTime']) : (d?['punchOutTime']);
      return Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(isIn ? 'First in' : 'Last out',
              style: AppTextStyles.caption
                  .copyWith(color: t.textTert, fontSize: 11)),
          const SizedBox(height: 2),
          Row(children: [
            Text(formatIstTime(time),
                style: AppTextStyles.bodySmall.copyWith(
                    color: t.textPrimary, fontWeight: FontWeight.w600)),
            if (row.recorded && time != null) ..._marks(which),
          ]),
        ]),
      );
    }

    return GestureDetector(
      onTap: row.recorded ? () => showLedgerDaySheet(row) : null,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: _card(t),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Text(DateFormat('EEE, dd MMM yyyy').format(row.date),
                  style: AppTextStyles.bodySmall.copyWith(
                      color: t.textPrimary, fontWeight: FontWeight.w600)),
            ),
            _chip(
                row.recorded ? row.statusLabel : '${row.statusLabel} (derived)',
                color),
          ]),
          if (row.recorded) ...[
            const SizedBox(height: 10),
            Row(children: [punch('in'), punch('out')]),
            const SizedBox(height: 8),
            Wrap(spacing: 12, runSpacing: 4, children: [
              _meta(t, 'Source', sourceLabel(d?['source']?.toString())),
              _meta(t, 'Worked', formatMinutes(d?['workingMinutes'])),
              if ((d?['overtimeMinutes'] ?? 0) is num &&
                  (d?['overtimeMinutes'] ?? 0) > 0)
                _meta(t, 'OT', formatMinutes(d?['overtimeMinutes'])),
              if (row.isLate) _meta(t, 'Flag', 'Late'),
              if (row.isEarly) _meta(t, 'Flag', 'Early checkout'),
            ]),
          ],
          if (row.anomalies.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
                row.anomalies
                    .map((a) => anomalyLabel(a['type']?.toString()))
                    .join(' · '),
                style: AppTextStyles.caption.copyWith(color: AppColors.danger)),
          ],
        ]),
      ),
    );
  }

  List<Widget> _marks(String which) {
    final d = row.day!;
    final isIn = which == 'in';
    final hasPhoto = (isIn ? d['photoIn'] : d['photoOut']) == true;
    final lat = isIn ? d['latitudeIn'] : d['latitudeOut'];
    final lng = isIn ? d['longitudeIn'] : d['longitudeOut'];
    final source =
        (isIn ? d['punchInSource'] : d['punchOutSource'])?.toString();
    final expected = _selfSources.contains(source);
    final label = isIn ? 'check-in' : 'check-out';
    final id = row.attendanceId;
    return [
      const SizedBox(width: 6),
      if (hasPhoto && id != null)
        InkWell(
          onTap: () => openDayPhoto(
              id,
              which,
              '${isIn ? 'Check-in' : 'Check-out'} photo — '
              '${DateFormat('EEE, dd MMM yyyy').format(row.date)}'),
          child: const Padding(
            padding: EdgeInsets.all(2),
            child: Icon(Icons.photo_camera_rounded,
                size: 16, color: AppColors.accent),
          ),
        )
      else if (expected)
        Text('No photo ',
            style: AppTextStyles.caption
                .copyWith(color: AppColors.warning, fontSize: 10)),
      if (lat != null && lng != null)
        InkWell(
          onTap: () => showPunchPlace(lat, lng, 'Place of the $label'),
          child: const Padding(
            padding: EdgeInsets.all(2),
            child: Icon(Icons.place_rounded, size: 16, color: AppColors.accent),
          ),
        )
      else if (expected)
        Text('No location',
            style: AppTextStyles.caption
                .copyWith(color: AppColors.warning, fontSize: 10)),
    ];
  }

  static Widget _meta(ThemeController t, String k, String v) =>
      Text.rich(TextSpan(children: [
        TextSpan(
            text: '$k ',
            style: AppTextStyles.caption.copyWith(color: t.textTert)),
        TextSpan(
            text: v,
            style: AppTextStyles.caption
                .copyWith(color: t.textPrimary, fontWeight: FontWeight.w600)),
      ]));
}

/// The detail of one recorded day, with its photos and places.
void showLedgerDaySheet(LedgerDay e) {
  final t = ThemeController.to;
  final d = e.day ?? const <String, dynamic>{};
  final id = e.attendanceId;

  Widget row(String label, Widget value) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
              width: 110,
              child: Text(label,
                  style: AppTextStyles.caption.copyWith(color: t.textTert))),
          Expanded(child: value),
        ]),
      );
  Widget text(String v) => Text(v,
      style: AppTextStyles.bodySmall
          .copyWith(color: t.textPrimary, fontWeight: FontWeight.w500));

  Widget punch(String which) {
    final isIn = which == 'in';
    final time = isIn ? d['punchInTime'] : d['punchOutTime'];
    final hasPhoto = (isIn ? d['photoIn'] : d['photoOut']) == true;
    final lat = isIn ? d['latitudeIn'] : d['latitudeOut'];
    final lng = isIn ? d['longitudeIn'] : d['longitudeOut'];
    return Row(children: [
      text(formatIstTime(time)),
      if (hasPhoto && id != null)
        IconButton(
          visualDensity: VisualDensity.compact,
          onPressed: () => openDayPhoto(
              id,
              which,
              '${isIn ? 'Check-in' : 'Check-out'} photo — '
              '${DateFormat('EEE, dd MMM yyyy').format(e.date)}'),
          icon: const Icon(Icons.photo_camera_rounded,
              size: 18, color: AppColors.accent),
        ),
      if (lat != null && lng != null)
        IconButton(
          visualDensity: VisualDensity.compact,
          onPressed: () => showPunchPlace(
              lat, lng, 'Place of the ${isIn ? 'check-in' : 'check-out'}'),
          icon: const Icon(Icons.place_rounded,
              size: 18, color: AppColors.accent),
        ),
    ]);
  }

  final color = LedgerStyle.of(e);
  Get.bottomSheet(
    Container(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
      decoration: BoxDecoration(
          color: t.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24))),
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                  color: t.border, borderRadius: BorderRadius.circular(100))),
          const SizedBox(height: 18),
          Row(children: [
            _chip(e.statusLabel, color),
            const Spacer(),
            Text(DateFormat('EEE, d MMM yyyy').format(e.date),
                style: AppTextStyles.caption.copyWith(color: t.textSec)),
          ]),
          const SizedBox(height: 18),
          row('Source', text(sourceLabel(d['source']?.toString()))),
          row('First in', punch('in')),
          row('Last out', punch('out')),
          row('Worked', text(formatMinutes(d['workingMinutes']))),
          if ((d['overtimeMinutes'] ?? 0) is num &&
              (d['overtimeMinutes'] ?? 0) > 0)
            row('Overtime', text(formatMinutes(d['overtimeMinutes']))),
          if (e.isLate || e.isEarly)
            row(
                'Flags',
                text([
                  if (e.isLate) 'Late',
                  if (e.isEarly) 'Early checkout',
                ].join(', '))),
          if (e.anomalies.isNotEmpty)
            row(
                'Anomalies',
                text(e.anomalies
                    .map((a) => anomalyLabel(a['type']?.toString()))
                    .join(', '))),
          if ((d['remarks'] ?? '').toString().isNotEmpty)
            row('Remarks', text(d['remarks'].toString())),
        ]),
      ),
    ),
    isScrollControlled: true,
  );
}

/// LedgerLegend — Recorded (solid), Derived (dashed), Markers.
class _LedgerLegend extends StatelessWidget {
  const _LedgerLegend();

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    Widget swatch(Color c, {bool dashed = false}) => SizedBox(
          width: 14,
          height: 14,
          child: dashed
              ? CustomPaint(painter: _DashedBorder(color: c))
              : DecoratedBox(
                  decoration: BoxDecoration(
                      color: c.withOpacity(0.18),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: c.withOpacity(0.6)))),
        );
    Widget item(Widget sw, String label) =>
        Row(mainAxisSize: MainAxisSize.min, children: [
          sw,
          const SizedBox(width: 5),
          Text(label,
              style: AppTextStyles.caption
                  .copyWith(color: t.textSec, fontSize: 11)),
        ]);
    Widget group(String title, List<Widget> items) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title,
                style: AppTextStyles.label
                    .copyWith(color: t.textTert, fontSize: 11)),
            const SizedBox(height: 4),
            Wrap(spacing: 12, runSpacing: 6, children: items),
          ]),
        );
    Widget mark(String m, Color c, String label) =>
        Row(mainAxisSize: MainAxisSize.min, children: [
          Text(m,
              style: TextStyle(
                  fontWeight: FontWeight.w800, color: c, fontSize: 12)),
          const SizedBox(width: 4),
          Text(label,
              style: AppTextStyles.caption
                  .copyWith(color: t.textSec, fontSize: 11)),
        ]);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      decoration: _card(t),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        group('Recorded', [
          item(swatch(AppColors.success), 'Present / WFH / Field work'),
          item(swatch(AppColors.warning), 'Half day'),
          item(swatch(AppColors.danger), 'Absent'),
          item(swatch(AppColors.info), 'Paid leave / Holiday'),
          item(swatch(AppColors.warning), 'Unpaid leave'),
          item(swatch(AppColors.textTertiary), 'Week off'),
        ]),
        group('Derived', [
          item(swatch(AppColors.danger, dashed: true),
              'Absent (derived — nothing recorded)'),
          item(swatch(AppColors.info, dashed: true),
              'Holiday (from the holiday calendar)'),
          item(swatch(AppColors.textTertiary, dashed: true),
              'Week off (from the calendar)'),
          item(swatch(AppColors.textTertiary, dashed: true), 'No record'),
          item(swatch(t.border, dashed: true), 'Upcoming'),
        ]),
        group('Markers', [
          mark('L', AppColors.warning, 'Late'),
          mark('E', AppColors.warning, 'Early checkout'),
          mark('!', AppColors.danger, 'Anomaly'),
        ]),
      ]),
    );
  }
}

/// The monthly summary strip — the portal's eight figures and its note.
class _SummaryStrip extends StatelessWidget {
  final MyAttendanceController ctrl;
  const _SummaryStrip({required this.ctrl});

  static const payableDaysLine =
      'Payable days: the working days in the month while employed, less '
      'loss-of-pay (LOP) days.';

  @override
  Widget build(BuildContext context) => Obx(() => _build());

  Widget _build() {
    final t = ThemeController.to;
    final c = ctrl.counts;
    final busy = ctrl.summaryLoading.value;
    final hasSummary = ctrl.summary.value != null;
    Widget stat(String label, String? value, Color color) => SizedBox(
          width: 74,
          child: Column(children: [
            Text(busy ? '—' : (value ?? '—'),
                style: AppTextStyles.headingSmall
                    .copyWith(color: color, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(label,
                textAlign: TextAlign.center,
                style: AppTextStyles.caption
                    .copyWith(color: t.textSec, fontSize: 11)),
          ]),
        );
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: _card(t),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Monthly summary',
            style: AppTextStyles.headingSmall.copyWith(color: t.textPrimary)),
        const SizedBox(height: 12),
        Wrap(alignment: WrapAlignment.spaceBetween, runSpacing: 12, children: [
          stat('Present', c['present'], AppColors.success),
          stat('Absent', c['absent'], AppColors.danger),
          stat('Half Day', c['halfDay'], AppColors.warning),
          stat('Leave', c['leave'], AppColors.info),
          stat('Late', c['late'], AppColors.warning),
          stat('Overtime', c['ot'], AppColors.accent),
          if (hasSummary) ...[
            stat('Payable days', c['payable'], t.textPrimary),
            stat('LOP days', c['lop'], AppColors.danger),
          ],
        ]),
        if (hasSummary) ...[
          const SizedBox(height: 10),
          Text(payableDaysLine,
              style: AppTextStyles.caption
                  .copyWith(color: t.textTert, fontSize: 11)),
        ],
      ]),
    );
  }
}

/// BRD §6.5 — a month given as monthly totals, one line per branch.
class _MonthTotalsCard extends StatelessWidget {
  final MyAttendanceController ctrl;
  const _MonthTotalsCard({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final totals = ctrl.monthTotals;
    String fig(dynamic v) => dayCount(v) ?? '—';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: _card(t),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
            '${DateFormat('MMMM yyyy').format(ctrl.activeMonth.value)}'
            ' — given as monthly totals',
            style: AppTextStyles.headingSmall.copyWith(color: t.textPrimary)),
        const SizedBox(height: 4),
        Text(
            'The days your payroll counts for the month — paid at most the '
            "run's working days",
            style: AppTextStyles.caption.copyWith(color: t.textTert)),
        const SizedBox(height: 10),
        for (final x in totals)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
                '${totals.length > 1 ? '${x['branchName'] ?? 'Branch ${x['branchId']}'}: ' : ''}'
                'Present ${fig(x['presentDays'])} · '
                'Paid leave ${fig(x['paidLeaveDays'])} · '
                'Casual leave ${fig(x['casualLeaveDays'])} · '
                '${fig(x['totalDays'])} days in all'
                '${(num.tryParse('${x['otDays'] ?? 0}') ?? 0) > 0 ? ' · OT days ${fig(x['otDays'])}' : ''}'
                ' · OT hours ${fig(x['otHours'])}',
                style: AppTextStyles.bodySmall.copyWith(color: t.textPrimary)),
          ),
      ]),
    );
  }
}
