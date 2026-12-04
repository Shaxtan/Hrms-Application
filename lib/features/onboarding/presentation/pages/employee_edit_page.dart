import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/network/api_client.dart';
import '../../../../shared/widgets/shared_widgets.dart';
import '../../../../shared/widgets/auth_image.dart';
import '../../data/employee_api.dart';
// Branch / Department / ClientCompany for the approval dialog's dropdowns.
import '../../domain/employee_models.dart';
import 'employee_controller.dart';

class EmployeeEditPage extends StatefulWidget {
  final int employeeId;
  const EmployeeEditPage({super.key, required this.employeeId});
  @override
  State<EmployeeEditPage> createState() => _EmployeeEditPageState();
}

class _EmployeeEditPageState extends State<EmployeeEditPage> {
  final _api = EmployeeApi();
  bool _loading = true, _saving = false, _editing = false;

  // ── Onboarding approval (mirrors the portal's EmployeeDetailPage) ─────────
  // A reviewer opens the record from the employee list or the approvals queue,
  // reads it, then decides here — the same place the portal puts it.
  bool _deciding = false;
  final _permissions = <String>{};
  int? _currentEmployeeId;

  bool get _canApprove => _permissions.contains('approval.act');

  /// The portal's gate: `employee.status === 'PENDING_APPROVAL'`.
  ///
  /// PENDING_ONBOARDING is accepted too, purely defensively — the backend
  /// re-validates on every approve, so a status this doesn't recognise costs a
  /// rejected call, never a wrong decision.
  bool get _awaitingApproval {
    final s = _status.toUpperCase();
    return s == 'PENDING_APPROVAL' || s == 'PENDING_ONBOARDING';
  }

  /// Segregation of duties — whoever raised the onboarding cannot approve it.
  /// The backend blocks self-approval as well; this just stops offering it.
  bool get _isRequester {
    final createdBy = _data['createdBy'];
    return createdBy != null &&
        _currentEmployeeId != null &&
        createdBy.toString() == _currentEmployeeId.toString();
  }

  bool get _showDecisionBar =>
      _awaitingApproval && _canApprove && !_isRequester;
  String? _error;
  Map<String, dynamic> _data = {};
  List<dynamic> _family = [], _emergency = [], _bank = [], _documents = [];
  String? _photoPath;
  int _selectedSection = 0;

  // Controllers
  late final TextEditingController _firstNameCtrl,
      _lastNameCtrl,
      _emailCtrl,
      _phoneCtrl;
  late final TextEditingController _designationCtrl,
      _departmentCtrl,
      _branchCtrl,
      _joiningDateCtrl;
  late final TextEditingController _bloodGroupCtrl,
      _fatherNameCtrl,
      _motherNameCtrl;
  late final TextEditingController _permanentAddrCtrl, _currentAddrCtrl;
  late final TextEditingController _panCtrl,
      _uanCtrl,
      _pfCtrl,
      _esicCtrl,
      _dobCtrl;
  String? _gender, _maritalStatus, _employmentType;

  static const _sections = [
    {
      'title': 'Personal',
      'icon': Icons.person_outline_rounded,
      'color': 0xFF4F46E5
    },
    {'title': 'Job', 'icon': Icons.work_outline_rounded, 'color': 0xFF16A34A},
    {
      'title': 'Bank & Tax',
      'icon': Icons.account_balance_outlined,
      'color': 0xFFD97706
    },
    {
      'title': 'Family',
      'icon': Icons.family_restroom_rounded,
      'color': 0xFF7C3AED
    },
    {
      'title': 'Emergency',
      'icon': Icons.emergency_rounded,
      'color': 0xFFEF4444
    },
    {
      'title': 'Documents',
      'icon': Icons.description_outlined,
      'color': 0xFF0EA5E9
    },
  ];

  static const _sectionFullNames = [
    'Personal Information',
    'Job Details',
    'Bank & Tax Details',
    'Family Members',
    'Emergency Contacts',
    'Documents',
  ];

  @override
  void initState() {
    super.initState();
    _firstNameCtrl = TextEditingController();
    _lastNameCtrl = TextEditingController();
    _emailCtrl = TextEditingController();
    _phoneCtrl = TextEditingController();
    _designationCtrl = TextEditingController();
    _departmentCtrl = TextEditingController();
    _branchCtrl = TextEditingController();
    _joiningDateCtrl = TextEditingController();
    _bloodGroupCtrl = TextEditingController();
    _fatherNameCtrl = TextEditingController();
    _motherNameCtrl = TextEditingController();
    _permanentAddrCtrl = TextEditingController();
    _currentAddrCtrl = TextEditingController();
    _panCtrl = TextEditingController();
    _uanCtrl = TextEditingController();
    _pfCtrl = TextEditingController();
    _esicCtrl = TextEditingController();
    _dobCtrl = TextEditingController();
    _fetchAll();
  }

  @override
  void dispose() {
    for (final c in [
      _firstNameCtrl,
      _lastNameCtrl,
      _emailCtrl,
      _phoneCtrl,
      _designationCtrl,
      _departmentCtrl,
      _branchCtrl,
      _joiningDateCtrl,
      _bloodGroupCtrl,
      _fatherNameCtrl,
      _motherNameCtrl,
      _permanentAddrCtrl,
      _currentAddrCtrl,
      _panCtrl,
      _uanCtrl,
      _pfCtrl,
      _esicCtrl,
      _dobCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  ThemeController get t => ThemeController.to;

  Future<void> _fetchAll() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await _api.getEmployeeById(widget.employeeId);
      _data = (res['data'] ?? res) as Map<String, dynamic>;
      _populateFields();
      final pUrl = _data['profilePhotoUrl'] ?? _data['profilePictureUrl'];
      _photoPath = (pUrl != null && pUrl.toString().isNotEmpty)
          ? pUrl.toString()
          : '/api/v1/employees/${widget.employeeId}/photo';
      try {
        _family = (_data['familyMembers'] as List?) ??
            await _api.getFamilyMembers(widget.employeeId);
      } catch (_) {}
      try {
        _emergency = (_data['emergencyContacts'] as List?) ??
            await _api.getEmergencyContacts(widget.employeeId);
      } catch (_) {}
      try {
        _bank = (_data['bankAccounts'] as List?) ??
            await _api.getBankAccounts(widget.employeeId);
      } catch (_) {}
      try {
        _documents = await _api.getEmployeeDocuments(widget.employeeId);
      } catch (_) {}
      // Best-effort, same as the approvals queue: if bootstrap can't be read
      // we assume no approval rights and simply don't offer the decision.
      try {
        final b = await _api.getBootstrap();
        final list = (b['permissions'] as List?) ?? const [];
        _permissions
          ..clear()
          ..addAll(list.map((e) => e.toString()));
        // Needed for the segregation-of-duties check below.
        final me = b['employeeId'] ?? b['employee']?['employeeId'];
        _currentEmployeeId =
            me is int ? me : int.tryParse(me?.toString() ?? '');
      } catch (_) {}
      _currentEmployeeId ??= await _readStoredEmployeeId();
      setState(() => _loading = false);
    } on DioException catch (e) {
      setState(() {
        _error = ApiFailure.fromDioException(e).message;
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _error = 'Failed to load: $e';
        _loading = false;
      });
    }
  }

  void _populateFields() {
    final d = _data;
    String fn = (d['firstName'] ?? '').toString(),
        ln = (d['lastName'] ?? '').toString();
    if (fn.isEmpty && ln.isEmpty) {
      final parts = (d['fullName'] ?? '')
          .toString()
          .trim()
          .split(RegExp(r'\s+'))
          .where((s) => s.isNotEmpty)
          .toList();
      fn = parts.isNotEmpty ? parts.first : '';
      ln = parts.length > 1 ? parts.sublist(1).join(' ') : '';
    }
    _firstNameCtrl.text = fn;
    _lastNameCtrl.text = ln;
    _emailCtrl.text = (d['email'] ?? '').toString();
    _phoneCtrl.text = (d['phone'] ?? d['mobileNumber'] ?? '').toString();
    _designationCtrl.text =
        (d['designationName'] ?? d['designation'] ?? '').toString();
    _departmentCtrl.text =
        (d['departmentName'] ?? d['department'] ?? '').toString();
    _branchCtrl.text = (d['branchName'] ?? d['branch'] ?? '').toString();
    _joiningDateCtrl.text = (d['joiningDate'] ?? '').toString();
    _dobCtrl.text = (d['dateOfBirth'] ?? '').toString();
    _bloodGroupCtrl.text = (d['bloodGroup'] ?? '').toString();
    _fatherNameCtrl.text =
        (d['fatherHusbandName'] ?? d['fatherName'] ?? '').toString();
    _motherNameCtrl.text = (d['motherName'] ?? '').toString();
    _permanentAddrCtrl.text = (d['permanentAddress'] ?? '').toString();
    _currentAddrCtrl.text = (d['currentAddress'] ?? '').toString();
    _panCtrl.text = (d['pan'] ?? '').toString();
    _uanCtrl.text = (d['uan'] ?? '').toString();
    _pfCtrl.text = (d['pfAccountNumber'] ?? '').toString();
    _esicCtrl.text = (d['esicNumber'] ?? '').toString();
    _gender = d['gender'];
    _maritalStatus = d['maritalStatus'];
    _employmentType = d['employmentType'];
  }

  String get _fullName => '${_firstNameCtrl.text} ${_lastNameCtrl.text}'.trim();
  String get _initials {
    final p = _fullName.split(' ').where((w) => w.isNotEmpty).toList();
    return p.length >= 2
        ? '${p[0][0]}${p[1][0]}'.toUpperCase()
        : (p.isNotEmpty ? p[0][0].toUpperCase() : '?');
  }

  String get _empCode => (_data['employeeCode'] ?? '').toString();
  String get _status => (_data['status'] ?? '').toString();

  /// Fixed-length fields that hold something of the wrong length.
  ///
  /// The input formatters above only run while someone is TYPING, so a record
  /// saved before these rules existed can still arrive holding an 11-digit
  /// mobile or a part-filled UAN. Checking here is what stops it going back to
  /// the backend unchanged. Each field is only judged when it has a value, so
  /// leaving an optional one blank is still fine.
  String? get _lengthProblem {
    String? check(String label, String value, int len) {
      final v = value.trim();
      return (v.isNotEmpty && v.length != len)
          ? '$label must be exactly $len digits.'
          : null;
    }

    return check('Mobile number', _phoneCtrl.text, 10) ??
        check('UAN', _uanCtrl.text, 12) ??
        check('ESIC number', _esicCtrl.text, 10);
  }

  Future<void> _save() async {
    final problem = _lengthProblem;
    if (problem != null) {
      Get.snackbar('Invalid', problem,
          backgroundColor: AppColors.warning,
          colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM,
          margin: const EdgeInsets.all(16));
      return;
    }

    setState(() => _saving = true);
    try {
      await _api.patchEmployee(widget.employeeId, {
        'firstName': _firstNameCtrl.text.trim(),
        'lastName': _lastNameCtrl.text.trim(),
        'email':
            _emailCtrl.text.trim().isNotEmpty ? _emailCtrl.text.trim() : null,
        'phone':
            _phoneCtrl.text.trim().isNotEmpty ? _phoneCtrl.text.trim() : null,
        'dateOfBirth':
            _dobCtrl.text.trim().isNotEmpty ? _dobCtrl.text.trim() : null,
        'gender': _gender,
        'bloodGroup': _bloodGroupCtrl.text.trim().isNotEmpty
            ? _bloodGroupCtrl.text.trim()
            : null,
        'maritalStatus': _maritalStatus,
        'fatherHusbandName': _fatherNameCtrl.text.trim().isNotEmpty
            ? _fatherNameCtrl.text.trim()
            : null,
        'motherName': _motherNameCtrl.text.trim().isNotEmpty
            ? _motherNameCtrl.text.trim()
            : null,
        'permanentAddress': _permanentAddrCtrl.text.trim().isNotEmpty
            ? _permanentAddrCtrl.text.trim()
            : null,
        'currentAddress': _currentAddrCtrl.text.trim().isNotEmpty
            ? _currentAddrCtrl.text.trim()
            : null,
        'pan': _panCtrl.text.trim().isNotEmpty ? _panCtrl.text.trim() : null,
        'uan': _uanCtrl.text.trim().isNotEmpty ? _uanCtrl.text.trim() : null,
      });
      setState(() {
        _saving = false;
        _editing = false;
      });
      if (Get.isRegistered<EmployeeController>())
        Get.find<EmployeeController>().fetchEmployees();
      Get.snackbar('Saved', '$_fullName updated.',
          backgroundColor: AppColors.success,
          colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM,
          margin: const EdgeInsets.all(16));
    } on DioException catch (e) {
      setState(() => _saving = false);
      Get.snackbar('Error', ApiFailure.fromDioException(e).message,
          backgroundColor: AppColors.danger,
          colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM,
          margin: const EdgeInsets.all(16));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Scaffold(
        backgroundColor: t.bg,
        appBar: AppBar(backgroundColor: t.surface, elevation: 0),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    if (_error != null) {
      return Scaffold(
        backgroundColor: t.bg,
        appBar: AppBar(backgroundColor: t.surface, elevation: 0),
        body: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.error_outline, color: AppColors.danger, size: 48),
            const SizedBox(height: 12),
            Text(_error!,
                style: AppTextStyles.bodySmall.copyWith(color: t.textSec)),
            const SizedBox(height: 12),
            ElevatedButton(onPressed: _fetchAll, child: const Text('Retry')),
          ]),
        ),
      );
    }

    final activeColor = Color(_sections[_selectedSection]['color'] as int);

    return Scaffold(
      backgroundColor: t.bg,
      appBar: AppBar(
        backgroundColor: t.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        titleSpacing: 0,
        title: Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Text(
            _editing ? 'Edit Employee' : 'Employee Details',
            style: AppTextStyles.headingMedium.copyWith(color: t.textPrimary),
          ),
        ),
        actions: [
          if (_editing) ...[
            TextButton(
              onPressed: () => setState(() {
                _editing = false;
                _populateFields();
              }),
              child: Text('Cancel',
                  style: AppTextStyles.buttonMedium.copyWith(color: t.textSec)),
            ),
            _saving
                ? const Padding(
                    padding: EdgeInsets.all(14),
                    child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2)))
                : TextButton(
                    onPressed: _save,
                    child: Text('Save',
                        style: AppTextStyles.buttonMedium
                            .copyWith(color: AppColors.accent)),
                  ),
          ] else
            IconButton(
              icon: const Icon(Icons.edit_rounded,
                  color: AppColors.accent, size: 20),
              onPressed: () => setState(() => _editing = true),
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(children: [
        // ── Compact Header ──
        _headerCard(),

        // ── Onboarding decision bar ──
        // Sits directly under the header, above the sections, so it is the
        // first thing a reviewer sees and the last thing they act on after
        // scrolling the record.
        if (_showDecisionBar) _approvalBar(),

        // ── Sidebar + Content ──
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Left Sidebar ──
              Container(
                width: 76,
                decoration: BoxDecoration(
                  color: t.surface,
                  border: Border(
                    right: BorderSide(color: t.border.withOpacity(0.5)),
                  ),
                ),
                child: ListView.builder(
                  padding: const EdgeInsets.only(top: 8, bottom: 20),
                  itemCount: _sections.length,
                  itemBuilder: (_, i) {
                    final sec = _sections[i];
                    final isActive = _selectedSection == i;
                    final color = Color(sec['color'] as int);
                    return GestureDetector(
                      onTap: () => setState(() => _selectedSection = i),
                      child: Container(
                        margin: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        decoration: BoxDecoration(
                          color: isActive
                              ? color.withOpacity(0.08)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isActive
                                ? color.withOpacity(0.25)
                                : Colors.transparent,
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(
                                color:
                                    isActive ? color.withOpacity(0.15) : t.bg,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(
                                sec['icon'] as IconData,
                                size: 18,
                                color: isActive ? color : t.textTert,
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              sec['title'] as String,
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: isActive
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: isActive ? color : t.textTert,
                                height: 1.1,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),

              // ── Right Content Panel ──
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Section title bar
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(
                          color: activeColor.withOpacity(0.05),
                          borderRadius: BorderRadius.circular(10),
                          border:
                              Border.all(color: activeColor.withOpacity(0.12)),
                        ),
                        child: Row(children: [
                          Icon(
                            _sections[_selectedSection]['icon'] as IconData,
                            color: activeColor,
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _sectionFullNames[_selectedSection],
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: activeColor,
                                letterSpacing: -0.2,
                              ),
                            ),
                          ),
                        ]),
                      ),
                      const SizedBox(height: 14),

                      // Section fields
                      ..._sectionContent(_selectedSection),

                      // Save button at bottom of any section in edit mode
                      if (_editing) ...[
                        const SizedBox(height: 20),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton(
                            onPressed: _saving ? null : _save,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.accent,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius:
                                    BorderRadius.circular(AppRadius.md),
                              ),
                              elevation: 0,
                            ),
                            child: _saving
                                ? const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2, color: Colors.white))
                                : Text('Save Changes',
                                    style: AppTextStyles.buttonLarge
                                        .copyWith(color: Colors.white)),
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ]),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // ONBOARDING DECISION — approve / reject from inside the record
  // ═══════════════════════════════════════════════════════════════════════════

  Widget _approvalBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: AppColors.warningLight,
        border: Border(bottom: BorderSide(color: t.border.withOpacity(0.5))),
      ),
      child: Row(children: [
        const Icon(Icons.pending_actions_rounded,
            color: AppColors.warning, size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Awaiting your approval',
                  style: AppTextStyles.bodySmall.copyWith(
                      color: AppColors.warning, fontWeight: FontWeight.w700)),
              Text('Review the sections below, then decide.',
                  style:
                      AppTextStyles.caption.copyWith(color: AppColors.warning)),
            ],
          ),
        ),
        if (_deciding)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12),
            child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2)),
          )
        else ...[
          _decisionButton(
            label: 'Reject',
            icon: Icons.close_rounded,
            fg: AppColors.danger,
            bg: AppColors.dangerLight,
            onTap: () => _openDecision(reject: true),
          ),
          const SizedBox(width: 8),
          _decisionButton(
            label: 'Approve',
            icon: Icons.check_rounded,
            fg: AppColors.success,
            bg: AppColors.successLight,
            onTap: () => _openDecision(reject: false),
          ),
        ],
      ]),
    );
  }

  Widget _decisionButton({
    required String label,
    required IconData icon,
    required Color fg,
    required Color bg,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: fg.withOpacity(0.35))),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, color: fg, size: 15),
          const SizedBox(width: 5),
          Text(label,
              style: AppTextStyles.bodySmall
                  .copyWith(color: fg, fontWeight: FontWeight.w600)),
        ]),
      ),
    );
  }

  /// Open the approve / reject dialog, then act on the result.
  ///
  /// Mirrors the portal's OnboardingApprovalModal: approving is the moment the
  /// final joining date and placement are settled, so the approver may correct
  /// both here. Every override is optional — an untouched approval posts `{}`
  /// and the backend keeps exactly what the supervisor captured.
  Future<void> _openDecision({required bool reject}) async {
    if (_deciding) return;

    final result = await showModalBottomSheet<_DecisionResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _OnboardingDecisionSheet(
        api: _api,
        reject: reject,
        employeeName: _fullName,
        capturedJoiningDate: (_data['joiningDate'] ?? '').toString(),
        capturedBranchId: _asInt(_data['branchId']),
        capturedDepartmentId: _asInt(_data['departmentId']),
      ),
    );
    if (result == null || !mounted) return;

    setState(() => _deciding = true);
    try {
      if (reject) {
        await _api.rejectOnboarding(widget.employeeId, result.reason);
        if (!mounted) return;
        await _fetchAll();
        if (!mounted) return;
        setState(() => _deciding = false);
        _afterDecision('Rejected', 'Onboarding rejected.', AppColors.danger);
      } else {
        // ADR-052: the version shown travels with the decision; the server
        // refuses (409) one the hire no longer has, so an approval is always
        // of what the approver actually read.
        final version = _asInt(_data['version']);
        final body =
            await _api.approveOnboardingWithMessage(widget.employeeId, {
          ...result.overrides,
          if (version != null) 'expectedVersion': version,
        });
        final data = (body['data'] as Map<String, dynamic>?) ?? {};
        if (!mounted) return;
        await _fetchAll();
        if (!mounted) return;
        setState(() => _deciding = false);

        final code = (data['employeeCode'] ?? '').toString();
        // The approval always stands; the login / access role may not have
        // been set up. Then the server's message says what to do — shown as
        // a warning, and the approval is never retried (BRD §4.1 §8).
        final warn = data['loginSetup'] == 'NOT_CREATED' ||
            data['roleAssigned'] == false;
        final serverMsg = body['message']?.toString().trim() ?? '';
        if (warn) {
          _afterDecision(
              'Approved — action needed',
              serverMsg.isNotEmpty
                  ? serverMsg
                  : 'Approved — but the login or the access role could not be '
                      'set up. Check Settings → Users and the Access editor.',
              AppColors.warning);
        } else {
          _afterDecision(
              'Approved',
              code.isEmpty
                  ? 'Onboarding approved — the employee is now pending salary setup.'
                  : 'Onboarding approved — employee code $code. The employee is now pending salary setup.',
              AppColors.success);
        }
      }
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _deciding = false);
      final msg = (e.response?.data is Map
              ? e.response?.data['message']?.toString()
              : null) ??
          ApiFailure.fromDioException(e).message;

      if (e.response?.statusCode == 409) {
        // The hire changed after this page was read — reload so the approver
        // reviews the new state before deciding again.
        await _fetchAll();
        Get.snackbar('Review again', msg,
            backgroundColor: AppColors.warning,
            colorText: Colors.white,
            snackPosition: SnackPosition.BOTTOM,
            duration: const Duration(seconds: 5),
            margin: const EdgeInsets.all(16));
        return;
      }
      // 403 (out of scope / segregation of duties), 422 (placement, missing
      // documents) and everything else surface the backend's own message.
      Get.snackbar(reject ? 'Could not reject' : 'Could not approve', msg,
          backgroundColor: AppColors.danger,
          colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM,
          duration: const Duration(seconds: 5),
          margin: const EdgeInsets.all(16));
    }
  }

  void _afterDecision(String title, String message, Color colour) {
    if (Get.isRegistered<EmployeeController>()) {
      Get.find<EmployeeController>().fetchEmployees();
    }
    Get.snackbar(title, message,
        backgroundColor: colour,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        duration: const Duration(seconds: 4),
        margin: const EdgeInsets.all(16));
  }

  static int? _asInt(dynamic v) =>
      v is int ? v : int.tryParse(v?.toString() ?? '');

  Future<int?> _readStoredEmployeeId() async {
    try {
      final raw = await const FlutterSecureStorage().read(key: 'employee_id');
      return int.tryParse(raw ?? '');
    } catch (_) {
      return null;
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // HEADER CARD — compact, inline with appbar area
  // ═══════════════════════════════════════════════════════════════════════════

  Widget _headerCard() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: t.surface,
        border: Border(bottom: BorderSide(color: t.border.withOpacity(0.5))),
      ),
      child: Row(children: [
        // Avatar
        Container(
          width: 52,
          height: 52,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(14)),
          child: AuthImage(
            url: _photoPath ?? '/api/v1/employees/${widget.employeeId}/photo',
            width: 52,
            height: 52,
            fit: BoxFit.cover,
            errorWidget: Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                    colors: [Color(0xFF4F46E5), Color(0xFF7C3AED)]),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Center(
                child: Text(_initials,
                    style: AppTextStyles.headingLarge
                        .copyWith(color: Colors.white, fontSize: 18)),
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        // Info
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Name
              Text(
                _fullName.isNotEmpty ? _fullName : 'Employee',
                style: AppTextStyles.headingSmall
                    .copyWith(color: t.textPrimary, fontSize: 15),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 2),
              // Code + Email row
              Row(children: [
                Text(
                  _empCode,
                  style: AppTextStyles.caption.copyWith(
                    color: t.textTert,
                    fontFamily: 'monospace',
                    fontSize: 11,
                  ),
                ),
                if (_emailCtrl.text.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Text('·',
                        style: TextStyle(color: t.textTert, fontSize: 11)),
                  ),
                  Expanded(
                    child: Text(
                      _emailCtrl.text,
                      style: AppTextStyles.caption
                          .copyWith(color: t.textTert, fontSize: 11),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ]),
              const SizedBox(height: 6),
              // Badges — fixed height row for proper alignment
              Row(children: [
                _badge(_status, _statusColor(_status), _statusBgColor(_status)),
                if (_employmentType != null) ...[
                  const SizedBox(width: 6),
                  _badge(
                    _employmentType!,
                    AppColors.accent,
                    AppColors.accentLight,
                  ),
                ],
              ]),
            ],
          ),
        ),
      ]),
    );
  }

  /// Uniform badge builder — same height, same padding, same font
  Widget _badge(String text, Color fg, Color bg) {
    return Container(
      height: 22,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(11),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: fg,
          fontSize: 10,
          fontWeight: FontWeight.w600,
          height: 1,
        ),
      ),
    );
  }

  Color _statusColor(String s) {
    switch (s.toUpperCase()) {
      case 'ACTIVE':
        return AppColors.success;
      case 'INACTIVE':
      case 'DEACTIVATED':
        return AppColors.danger;
      case 'PENDING':
      case 'PENDING_ONBOARDING':
        return AppColors.warning;
      default:
        return t.textSec;
    }
  }

  Color _statusBgColor(String s) {
    switch (s.toUpperCase()) {
      case 'ACTIVE':
        return AppColors.successLight;
      case 'INACTIVE':
      case 'DEACTIVATED':
        return AppColors.dangerLight;
      case 'PENDING':
      case 'PENDING_ONBOARDING':
        return AppColors.warningLight;
      default:
        return t.bg;
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // SECTION CONTENT
  // ═══════════════════════════════════════════════════════════════════════════

  List<Widget> _sectionContent(int index) {
    switch (index) {
      case 0:
        return [
          _fieldRow('First Name', _firstNameCtrl, required: true),
          _fieldRow('Last Name', _lastNameCtrl),
          _fieldRow('Date of Birth', _dobCtrl),
          _ddRow(
              'Gender',
              _gender,
              ['MALE', 'FEMALE', 'OTHER', 'PREFER_NOT_TO_SAY'],
              (v) => setState(() => _gender = v)),
          _fieldRow('Blood Group', _bloodGroupCtrl),
          _ddRow(
              'Marital Status',
              _maritalStatus,
              ['SINGLE', 'MARRIED', 'DIVORCED', 'WIDOWED'],
              (v) => setState(() => _maritalStatus = v)),
          // Mobile: digits only, hard stop at 10 — same rule as Add Employee.
          _fieldRow('Phone', _phoneCtrl,
              keyboard: TextInputType.phone,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(10),
              ]),
          _fieldRow('Email', _emailCtrl, keyboard: TextInputType.emailAddress),
          _fieldRow("Father/Husband Name", _fatherNameCtrl),
          _fieldRow("Mother's Name", _motherNameCtrl),
          _fieldRow('Permanent Address', _permanentAddrCtrl, maxLines: 2),
          _fieldRow('Current Address', _currentAddrCtrl, maxLines: 2),
        ];
      case 1:
        return [
          _infoRow('Employment Type', _employmentType ?? '—'),
          _infoRow('Status', _status),
          _fieldRow('Designation', _designationCtrl),
          _fieldRow('Department', _departmentCtrl),
          _fieldRow('Branch', _branchCtrl),
          _fieldRow('Joining Date', _joiningDateCtrl),
          _infoRow(
              'Aadhaar',
              (_data['aadhaarLast4'] ?? _data['aadhaarNumber'] ?? '—')
                  .toString()),
        ];
      case 2:
        return [
          _fieldRow('PAN', _panCtrl),
          // UAN = 12 digits, ESIC = 10 digits — matching Add Employee.
          _fieldRow('UAN', _uanCtrl,
              keyboard: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(12),
              ]),
          _fieldRow('PF Account', _pfCtrl),
          _fieldRow('ESIC', _esicCtrl,
              keyboard: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(10),
              ]),
          if (_bank.isNotEmpty) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text('Bank Accounts',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: t.textSec)),
            ),
            ..._bank.map((b) => _bankCard(b as Map<String, dynamic>)),
          ] else
            _emptyMsg('No bank accounts on file.'),
        ];
      case 3:
        return _family.isEmpty
            ? [_emptyMsg('No family members on file.')]
            : _family
                .map((f) => _familyCard(f as Map<String, dynamic>))
                .toList();
      case 4:
        return _emergency.isEmpty
            ? [_emptyMsg('No emergency contacts on file.')]
            : _emergency
                .map((c) => _emergencyCard(c as Map<String, dynamic>))
                .toList();
      case 5:
        return _documents.isEmpty
            ? [_emptyMsg('No documents on file.')]
            : _documents
                .map((d) => _documentCard(d as Map<String, dynamic>))
                .toList();
      default:
        return [];
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // FIELD / INFO WIDGETS
  // ═══════════════════════════════════════════════════════════════════════════

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(label,
                style: TextStyle(
                    fontSize: 12,
                    color: t.textTert,
                    fontWeight: FontWeight.w400)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              value.isNotEmpty ? value : '—',
              style: TextStyle(
                fontSize: 13,
                color: value.isNotEmpty ? t.textPrimary : t.textTert,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _fieldRow(String label, TextEditingController ctrl,
      {bool required = false,
      TextInputType? keyboard,
      int maxLines = 1,
      List<TextInputFormatter>? inputFormatters}) {
    if (!_editing) return _infoRow(label, ctrl.text);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Text(label, style: AppTextStyles.label.copyWith(color: t.textSec)),
            if (required)
              const Text(' *',
                  style: TextStyle(color: AppColors.danger, fontSize: 12)),
          ]),
          const SizedBox(height: 6),
          TextField(
            controller: ctrl,
            keyboardType: keyboard,
            maxLines: maxLines,
            inputFormatters: inputFormatters,
            style: AppTextStyles.bodyMedium.copyWith(color: t.textPrimary),
            decoration: InputDecoration(
              filled: true,
              fillColor: t.surfaceVar,
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  borderSide: BorderSide(color: t.border)),
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  borderSide: BorderSide(color: t.border)),
              focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  borderSide:
                      const BorderSide(color: AppColors.accent, width: 2)),
              contentPadding: EdgeInsets.symmetric(
                  horizontal: 12, vertical: maxLines > 1 ? 12 : 10),
            ),
          ),
        ],
      ),
    );
  }

  Widget _ddRow(String label, String? value, List<String> options,
      void Function(String?) onChanged) {
    if (!_editing) return _infoRow(label, value ?? '—');
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: AppTextStyles.label.copyWith(color: t.textSec)),
          const SizedBox(height: 6),
          DropdownButtonFormField<String>(
            value: value,
            items: options
                .map((v) => DropdownMenuItem(value: v, child: Text(v)))
                .toList(),
            onChanged: onChanged,
            style: AppTextStyles.bodyMedium.copyWith(color: t.textPrimary),
            dropdownColor: t.surface,
            decoration: InputDecoration(
              filled: true,
              fillColor: t.surfaceVar,
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  borderSide: BorderSide(color: t.border)),
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  borderSide: BorderSide(color: t.border)),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            ),
          ),
        ],
      ),
    );
  }

  Widget _emptyMsg(String msg) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.inbox_outlined,
              color: t.textTert.withOpacity(0.4), size: 36),
          const SizedBox(height: 6),
          Text(msg, style: AppTextStyles.caption.copyWith(color: t.textTert)),
        ]),
      ));

  Widget _meta(IconData icon, String text) => Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(children: [
        Icon(icon, size: 13, color: t.textTert),
        const SizedBox(width: 6),
        Expanded(
          child: Text(text, style: TextStyle(color: t.textSec, fontSize: 11)),
        ),
      ]));

  // ═══════════════════════════════════════════════════════════════════════════
  // CARD WIDGETS — bank, family, emergency, document
  // ═══════════════════════════════════════════════════════════════════════════

  Widget _bankCard(Map<String, dynamic> m) => Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: t.bg,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: t.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
              child: Text(m['bankName'] ?? 'Bank',
                  style: AppTextStyles.bodySmall.copyWith(
                      fontWeight: FontWeight.w600, color: t.textPrimary))),
          if (m['isPrimary'] == true)
            _badge('Primary', AppColors.success, AppColors.successLight),
        ]),
        const SizedBox(height: 6),
        // The backend returns the account number MASKED by default
        // (accountNumberMasked, e.g. "****1234"); an approver / HR reveal
        // returns the plain accountNumber. Prefer masked → plain → dash.
        _meta(Icons.account_balance_outlined,
            'A/c: ${m['accountNumberMasked'] ?? m['accountNumber'] ?? '—'}'),
        _meta(Icons.code_rounded, 'IFSC: ${m['ifscCode'] ?? '—'}'),
        _meta(Icons.person_outline, 'Holder: ${m['accountHolderName'] ?? '—'}'),
        _meta(Icons.credit_card_outlined, 'Type: ${m['accountType'] ?? '—'}'),
      ]));

  Widget _familyCard(Map<String, dynamic> m) => Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: t.bg,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: t.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
              child: Text(m['fullName'] ?? '',
                  style: AppTextStyles.bodySmall.copyWith(
                      fontWeight: FontWeight.w600, color: t.textPrimary))),
          _badge(
            m['relationship'] ?? '',
            AppColors.accent,
            AppColors.accentLight,
          ),
        ]),
        const SizedBox(height: 4),
        if (m['dateOfBirth'] != null)
          _meta(Icons.cake_outlined, 'DOB: ${m['dateOfBirth']}'),
        if (m['phone'] != null && m['phone'].toString().isNotEmpty)
          _meta(Icons.phone_outlined, m['phone'].toString()),
        if (m['gender'] != null)
          _meta(Icons.person_outline, m['gender'].toString()),
        if (m['isNominee'] == true)
          _meta(Icons.star_outline_rounded,
              'Nominee — ${m['nomineeSharePercent'] ?? 0}% share'),
        if (m['isDependent'] == true)
          _meta(Icons.family_restroom_rounded, 'Dependent'),
        if (m['isEmergencyContact'] == true)
          _meta(Icons.emergency_rounded, 'Emergency Contact'),
      ]));

  Widget _emergencyCard(Map<String, dynamic> m) => Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: t.bg,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: t.border)),
      child: Row(children: [
        Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
                color: AppColors.dangerLight,
                borderRadius: BorderRadius.circular(10)),
            child: const Icon(Icons.emergency_rounded,
                color: AppColors.danger, size: 18)),
        const SizedBox(width: 10),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(m['contactName'] ?? '',
              style: AppTextStyles.bodySmall
                  .copyWith(fontWeight: FontWeight.w600, color: t.textPrimary)),
          Text(
              '${m['relationship'] ?? ''} ${m['isPrimary'] == true ? '· Primary' : ''}',
              style: AppTextStyles.caption.copyWith(color: t.textSec)),
          if (m['phone'] != null)
            Text(m['phone'].toString(),
                style: AppTextStyles.caption.copyWith(color: t.textTert)),
          if (m['email'] != null)
            Text(m['email'].toString(),
                style: AppTextStyles.caption.copyWith(color: t.textTert)),
        ])),
      ]));

  Color _docColor(String type) {
    if (type.contains('AADHAAR')) return AppColors.info;
    if (type.contains('BANK')) return AppColors.success;
    if (type.contains('PAN')) return AppColors.warning;
    return AppColors.accent;
  }

  IconData _docIcon(String type) {
    if (type.contains('AADHAAR')) return Icons.badge_outlined;
    if (type.contains('BANK')) return Icons.account_balance_outlined;
    if (type.contains('PAN')) return Icons.credit_card_outlined;
    return Icons.description_outlined;
  }

  Widget _documentCard(Map<String, dynamic> m) {
    final docType = (m['documentType'] ?? m['type'] ?? '').toString();
    final category = (m['documentCategory'] ?? m['category'] ?? '').toString();
    final fileName =
        (m['originalFilename'] ?? m['fileName'] ?? docType).toString();
    final uploadedAt = (m['createdAt'] ?? m['uploadedAt'] ?? '').toString();
    final docId = m['id'] ?? m['documentId'];
    return Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: t.bg,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: t.border)),
        child: Row(children: [
          Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                  color: _docColor(docType).withOpacity(0.1),
                  borderRadius: BorderRadius.circular(10)),
              child:
                  Icon(_docIcon(docType), color: _docColor(docType), size: 20)),
          const SizedBox(width: 10),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(docType,
                    style: AppTextStyles.bodySmall.copyWith(
                        fontWeight: FontWeight.w600, color: t.textPrimary)),
                Text('$category · $fileName',
                    style: AppTextStyles.caption
                        .copyWith(color: t.textSec, fontSize: 10)),
                if (uploadedAt.length >= 10)
                  Text('Uploaded: ${uploadedAt.substring(0, 10)}',
                      style: AppTextStyles.caption
                          .copyWith(color: t.textTert, fontSize: 10)),
              ])),
          if (docId != null)
            IconButton(
                icon:
                    Icon(Icons.visibility_outlined, color: t.textSec, size: 18),
                onPressed: () {
                  showDialog(
                      context: context,
                      builder: (_) => Dialog(
                          child: Container(
                              constraints: const BoxConstraints(
                                  maxWidth: 500, maxHeight: 500),
                              clipBehavior: Clip.antiAlias,
                              decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(12)),
                              child: AuthImage(
                                  url: '/api/v1/documents/$docId/download',
                                  fit: BoxFit.contain,
                                  errorWidget: const Center(
                                      child: Padding(
                                          padding: EdgeInsets.all(32),
                                          child: Text(
                                              'Cannot preview this file type.')))))));
                }),
        ]));
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// ONBOARDING DECISION SHEET — the mobile twin of the portal's
// OnboardingApprovalModal (src/pages/employee/components/OnboardingApprovalModal.jsx)
//
// Approving is the moment the FINAL joining date and placement are settled, so
// the approver may correct both here. Every override is OPTIONAL: an untouched
// approval returns an empty map and the backend keeps what the supervisor
// captured. Approval never activates anyone — it lands the hire in
// PENDING_SALARY_SETUP, which is what the confirm button says.
//
// THE DEPARTMENT IS OPTIONAL and never blocks an approval. It is offered
// because a department belongs to a branch: the placement validator accepts
// only a GLOBAL department or one assigned to that branch's client, so the
// list shows only the selected branch's effective departments. Changing the
// branch drops a selection the new branch does not offer — a stale department
// must not survive a branch change.
// ═══════════════════════════════════════════════════════════════════════════════
class _DecisionResult {
  /// Only CHANGED values travel (approve). Empty == "keep everything".
  final Map<String, dynamic> overrides;
  final String reason; // reject only
  const _DecisionResult({this.overrides = const {}, this.reason = ''});
}

class _OnboardingDecisionSheet extends StatefulWidget {
  final EmployeeApi api;
  final bool reject;
  final String employeeName;
  final String capturedJoiningDate; // ISO yyyy-MM-dd
  final int? capturedBranchId;
  final int? capturedDepartmentId;

  const _OnboardingDecisionSheet({
    required this.api,
    required this.reject,
    required this.employeeName,
    required this.capturedJoiningDate,
    required this.capturedBranchId,
    required this.capturedDepartmentId,
  });

  @override
  State<_OnboardingDecisionSheet> createState() =>
      _OnboardingDecisionSheetState();
}

class _OnboardingDecisionSheetState extends State<_OnboardingDecisionSheet> {
  final _reasonCtrl = TextEditingController();
  String? _reasonError;

  late String _joiningDate; // ISO yyyy-MM-dd, '' when unknown
  int? _branchId;
  int? _branchClientId;
  int? _departmentId;

  List<Branch> _branches = [];
  Map<int, String> _companyNames = {};
  bool _branchesLoading = true;

  List<Department> _departments = [];
  bool _deptLoading = false;
  bool _deptFailed = false;

  ThemeController get t => ThemeController.to;

  @override
  void initState() {
    super.initState();
    _joiningDate = _isoOnly(widget.capturedJoiningDate);
    _branchId = widget.capturedBranchId;
    _departmentId = widget.capturedDepartmentId;
    if (!widget.reject) _loadBranches();
  }

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  /// ISO yyyy-MM-dd — what the backend LocalDate binder expects.
  static String _isoOnly(String v) => v.length >= 10 ? v.substring(0, 10) : '';

  static String _pretty(String iso) {
    if (iso.length < 10) return 'Not set';
    return '${iso.substring(8, 10)}-${iso.substring(5, 7)}-${iso.substring(0, 4)}';
  }

  bool get _branchChanged =>
      _branchId != null && _branchId != widget.capturedBranchId;

  // ── Loading ───────────────────────────────────────────────────────────────

  /// GET /api/v1/branches?activeOnly=true, plus the client companies so each
  /// option reads "Company › Branch (code)" — the portal's grouped label, so
  /// two branches sharing a name in different companies can be told apart.
  Future<void> _loadBranches() async {
    try {
      final branches = await widget.api.getBranches();
      Map<int, String> names = {};
      try {
        final companies = await widget.api.getClientCompanies();
        names = {for (final c in companies) c.id: c.clientName};
      } catch (_) {
        // The options show the branch alone — never a reason to block.
      }
      if (!mounted) return;
      setState(() {
        _branches = branches;
        _companyNames = names;
        _branchesLoading = false;
        _branchClientId = _branchFor(_branchId)?.clientCompanyId;
      });
      if (_branchId != null) _loadDepartments(_branchId!);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _branches = [];
        _branchesLoading = false;
      });
    }
  }

  Branch? _branchFor(int? id) {
    if (id == null) return null;
    for (final b in _branches) {
      if (b.id == id) return b;
    }
    return null;
  }

  /// GET /api/v1/branches/{id}/effective-departments — tenant-wide globals plus
  /// the branch's own client-specific assignments, the same set the backend
  /// placement validator accepts.
  Future<void> _loadDepartments(int branchId) async {
    setState(() {
      _deptLoading = true;
      _deptFailed = false;
    });
    try {
      final list = await widget.api.getEffectiveDepartments(branchId);
      if (!mounted) return;
      setState(() {
        _departments = list;
        _deptLoading = false;
        // Drop a selection the new branch does not offer.
        if (_departmentId != null && !list.any((d) => d.id == _departmentId)) {
          _departmentId = null;
        }
      });
    } catch (_) {
      if (!mounted) return;
      // If we cannot prove the department is valid for this branch we must not
      // offer to submit it. The department is optional, so approval continues.
      setState(() {
        _departments = [];
        _departmentId = null;
        _deptLoading = false;
        _deptFailed = true;
      });
    }
  }

  // ── Labels, copied from the portal ────────────────────────────────────────

  String _branchLabel(Branch b) {
    final company =
        b.clientCompanyId == null ? null : _companyNames[b.clientCompanyId!];
    final base = [company, b.branchName]
        .where((s) => s != null && s.isNotEmpty)
        .join(' › ');
    return b.branchCode != null && b.branchCode!.isNotEmpty
        ? '$base (${b.branchCode})'
        : base;
  }

  /// A null clientCompanyId means a tenant-wide department — the portal marks
  /// those "(global)", the same convention the hire wizard uses.
  String _deptLabel(Department d) => d.clientCompanyId == null
      ? '${d.departmentName} (global)'
      : d.departmentName;

  String get _departmentHint {
    if (_branchId == null) return 'Select a branch first';
    if (_deptLoading) return 'Loading departments…';
    if (_deptFailed) return 'Could not load departments';
    if (_departments.isEmpty) return 'No departments at this branch';
    return _branchChanged ? 'No department' : '— Keep captured department —';
  }

  String get _departmentHelp {
    if (_deptFailed) {
      return 'Optional — the departments could not be loaded; approve without '
          'one, or close and retry.';
    }
    if (!_deptLoading && _branchId != null && _departments.isEmpty) {
      return 'Optional — this branch has no departments, so the hire is '
          'approved without one.';
    }
    if (_branchChanged) {
      return 'Optional. Departments of the new branch are listed — leave it '
          'empty for no department.';
    }
    return 'Optional. Only departments valid for the selected branch are '
        'listed. Leave as-is to keep the captured department.';
  }

  // ── Submit ────────────────────────────────────────────────────────────────

  /// Only CHANGED values travel. An approver who touched nothing sends `{}`,
  /// identical to the body-less call this endpoint was built for.
  Map<String, dynamic> _buildOverrides() {
    final overrides = <String, dynamic>{};
    final captured = _isoOnly(widget.capturedJoiningDate);
    if (_joiningDate.isNotEmpty && _joiningDate != captured) {
      overrides['joiningDate'] = _joiningDate;
    }

    if (_branchChanged) {
      overrides['branchId'] = _branchId;
      // The client travels with the branch: a cross-client change that left the
      // pending client pointing at the OLD client would be inconsistent even
      // though the branch itself is valid.
      if (_branchClientId != null) {
        overrides['clientCompanyId'] = _branchClientId;
      }
      // A department picked for the new branch travels; none picked → the
      // backend drops the captured one.
      if (_departmentId != null) overrides['departmentId'] = _departmentId;
    } else if (_departmentId != null &&
        _departmentId != widget.capturedDepartmentId) {
      overrides['departmentId'] = _departmentId;
    }
    return overrides;
  }

  void _submit() {
    if (widget.reject) {
      final reason = _reasonCtrl.text.trim();
      // The portal requires at least 5 characters, so the backend never sees
      // a rejection the creator cannot act on.
      if (reason.length < 5) {
        setState(() =>
            _reasonError = 'Please provide a reason (at least 5 characters).');
        return;
      }
      Navigator.of(context).pop(_DecisionResult(reason: reason));
      return;
    }
    Navigator.of(context).pop(_DecisionResult(overrides: _buildOverrides()));
  }

  Future<void> _pickJoiningDate() async {
    final initial = _joiningDate.length >= 10
        ? (DateTime.tryParse(_joiningDate) ?? DateTime.now())
        : DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    setState(() => _joiningDate = '${picked.year.toString().padLeft(4, '0')}-'
        '${picked.month.toString().padLeft(2, '0')}-'
        '${picked.day.toString().padLeft(2, '0')}');
  }

  // ── UI ────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final reject = widget.reject;
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.88),
        decoration: BoxDecoration(
          color: t.surface,
          borderRadius:
              const BorderRadius.vertical(top: Radius.circular(AppRadius.xl)),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          // Grabber
          Container(
            width: 40,
            height: 4,
            margin: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
                color: t.border, borderRadius: BorderRadius.circular(2)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Row(children: [
              Expanded(
                child: Text(reject ? 'Reject Onboarding' : 'Approve Onboarding',
                    style: AppTextStyles.headingMedium
                        .copyWith(color: t.textPrimary)),
              ),
              IconButton(
                icon: Icon(Icons.close_rounded, color: t.textSec, size: 20),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ]),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _intro(reject),
                  const SizedBox(height: 18),
                  if (reject) _rejectReason() else ..._approveFields(),
                ],
              ),
            ),
          ),
          // Footer
          Container(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: t.border)),
            ),
            child: Row(children: [
              Expanded(
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text('Cancel',
                      style: AppTextStyles.buttonMedium
                          .copyWith(color: t.textSec)),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: ElevatedButton(
                  onPressed: _submit,
                  style: ElevatedButton.styleFrom(
                    backgroundColor:
                        reject ? AppColors.danger : AppColors.accent,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadius.md)),
                  ),
                  // The arrow is the point: approval is NOT activation — it
                  // hands the hire to whoever sets pay.
                  child: Text(
                      reject
                          ? 'Confirm Reject'
                          : 'Approve → Pending Salary Setup',
                      textAlign: TextAlign.center,
                      style: AppTextStyles.buttonMedium
                          .copyWith(color: Colors.white)),
                ),
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _intro(bool reject) {
    final name =
        widget.employeeName.isEmpty ? 'this hire' : widget.employeeName;
    return RichText(
      text: TextSpan(
        style: AppTextStyles.bodySmall.copyWith(color: t.textSec, height: 1.45),
        children: reject
            ? [
                const TextSpan(text: 'Reject the onboarding for '),
                TextSpan(
                    text: name,
                    style: TextStyle(
                        fontWeight: FontWeight.w700, color: t.textPrimary)),
                const TextSpan(
                    text: '? The record is kept so the creator can fix the '
                        'details and resubmit.'),
              ]
            : [
                const TextSpan(text: 'Approve the onboarding for '),
                TextSpan(
                    text: name,
                    style: TextStyle(
                        fontWeight: FontWeight.w700, color: t.textPrimary)),
                const TextSpan(text: '? They move to '),
                TextSpan(
                    text: 'Pending Salary Setup',
                    style: TextStyle(
                        fontWeight: FontWeight.w700, color: t.textPrimary)),
                const TextSpan(
                    text: ' — compensation must be set before they can be '
                        'activated.'),
              ],
      ),
    );
  }

  Widget _rejectReason() {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Reason for Rejection *',
          style: AppTextStyles.label.copyWith(color: t.textSec)),
      const SizedBox(height: 6),
      TextField(
        controller: _reasonCtrl,
        maxLines: 3,
        autofocus: true,
        onChanged: (_) {
          if (_reasonError != null) setState(() => _reasonError = null);
        },
        style: AppTextStyles.bodyMedium.copyWith(color: t.textPrimary),
        decoration: InputDecoration(
          hintText: 'Explain what needs fixing so the creator can correct it…',
          errorText: _reasonError,
          filled: true,
          fillColor: t.surfaceVar,
          border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(AppRadius.md),
              borderSide: BorderSide(color: t.border)),
          enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(AppRadius.md),
              borderSide: BorderSide(color: t.border)),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        ),
      ),
    ]);
  }

  List<Widget> _approveFields() {
    return [
      // ── Joining Date ──
      Text('Joining Date',
          style: AppTextStyles.label.copyWith(color: t.textSec)),
      const SizedBox(height: 6),
      GestureDetector(
        onTap: _pickJoiningDate,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          decoration: BoxDecoration(
            color: t.surfaceVar,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: t.border),
          ),
          child: Row(children: [
            Expanded(
              child: Text(_pretty(_joiningDate),
                  style: AppTextStyles.bodyMedium.copyWith(
                      color:
                          _joiningDate.isEmpty ? t.textTert : t.textPrimary)),
            ),
            Icon(Icons.calendar_today_rounded, size: 17, color: t.textSec),
          ]),
        ),
      ),
      const SizedBox(height: 6),
      Text(
          'Leave as-is to keep the date captured at onboarding. The approved '
          'date is the authoritative one.',
          style: AppTextStyles.caption.copyWith(color: t.textTert)),
      const SizedBox(height: 16),

      // ── Branch ──
      Text('Branch', style: AppTextStyles.label.copyWith(color: t.textSec)),
      const SizedBox(height: 6),
      _dropdown<int>(
        value: _branchId,
        hint: _branchesLoading
            ? 'Loading branches…'
            : (_branches.isEmpty
                ? 'No branches configured'
                : '— Keep captured branch —'),
        enabled: !_branchesLoading && _branches.isNotEmpty,
        items: _branches
            .map((b) => DropdownMenuItem(
                value: b.id,
                child: Text(_branchLabel(b), overflow: TextOverflow.ellipsis)))
            .toList(),
        onChanged: (v) {
          setState(() {
            _branchId = v;
            _branchClientId = _branchFor(v)?.clientCompanyId;
            _departments = [];
            _deptFailed = false;
            // A department must never outlive the branch that justified it.
            if (v != widget.capturedBranchId) _departmentId = null;
          });
          if (v != null) _loadDepartments(v);
        },
      ),
      const SizedBox(height: 16),

      // ── Department ──
      Text('Department', style: AppTextStyles.label.copyWith(color: t.textSec)),
      const SizedBox(height: 6),
      _dropdown<int>(
        value: _departments.any((d) => d.id == _departmentId)
            ? _departmentId
            : null,
        hint: _departmentHint,
        enabled: _branchId != null && !_deptLoading && _departments.isNotEmpty,
        items: _departments
            .map((d) => DropdownMenuItem(
                value: d.id,
                child: Text(_deptLabel(d), overflow: TextOverflow.ellipsis)))
            .toList(),
        onChanged: (v) => setState(() => _departmentId = v),
      ),
      const SizedBox(height: 6),
      Text(_departmentHelp,
          style: AppTextStyles.caption.copyWith(color: t.textTert)),
    ];
  }

  Widget _dropdown<T>({
    required T? value,
    required String hint,
    required bool enabled,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) {
    return DropdownButtonFormField<T>(
      value: value,
      items: items,
      onChanged: enabled ? onChanged : null,
      isExpanded: true,
      hint: Text(hint,
          overflow: TextOverflow.ellipsis,
          style: AppTextStyles.bodyMedium.copyWith(color: t.textTert)),
      style: AppTextStyles.bodyMedium.copyWith(color: t.textPrimary),
      dropdownColor: t.surface,
      decoration: InputDecoration(
        filled: true,
        fillColor: t.surfaceVar,
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: BorderSide(color: t.border)),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: BorderSide(color: t.border)),
        disabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: BorderSide(color: t.border.withOpacity(0.5))),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      ),
    );
  }
}
