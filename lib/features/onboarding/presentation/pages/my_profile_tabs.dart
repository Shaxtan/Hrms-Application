import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/auth_image.dart';
import '../../../../shared/widgets/shared_widgets.dart';
import '../../data/employee_api.dart';
import '../../data/self_service_api.dart';
import 'login_page.dart'; // AuthController (logout)
import 'profile_page.dart';

// ═══════════════════════════════════════════════════════════════════════════════
// MY PROFILE — TABS, as on the portal's pages/profile/MyProfilePage.jsx
//
//   About me        EmployeeBasicTab (selfService) + "Your ID card"
//   My bank and PF  EmployeeBankTab  (selfService — "Change my bank accounts")
//   My documents    EmployeeDocumentsTab (selfService — "Add documents")
//   My pay          MyPayTab          (payroll.self.payslip)
//   My leave        EmployeeLeaveTab  (leave.self.read | leave.read)
//   My attendance   EmployeeAttendanceTab (attendance.self.read | attendance.read)
//
// Documents shows with document.self.read | document.read. The permissions are
// the ones GET /api/v1/me/bootstrap gives this login.
//
// Also here: the Emergency Contacts and Bank Accounts parts of Edit Profile
// (EditProfilePage.jsx), the payslip detail (PayslipDetailPage.jsx) and
// Active Sessions (ActiveSessionsPage.jsx).
// ═══════════════════════════════════════════════════════════════════════════════

// ── small helpers ─────────────────────────────────────────────────────────────
String _s(dynamic v) => v == null ? '' : v.toString().trim();

int? _intOf(dynamic v) => v is int ? v : int.tryParse(v?.toString() ?? '');

String? _orNull(dynamic v) {
  final s = _s(v);
  return s.isEmpty ? null : s;
}

/// "2026-04-01" → "01 Apr 2026" ('' when not a date).
String _date(dynamic v, [String fmt = 'dd MMM yyyy']) {
  final s = _s(v);
  if (s.isEmpty) return '';
  final d = DateTime.tryParse(s.length >= 10 ? s.substring(0, 10) : s);
  return d == null ? s : DateFormat(fmt).format(d);
}

/// "FULL_TIME" → "FULL TIME" (the portal's replace(/_/g, ' ')).
String _spaced(dynamic v) => _s(v).replaceAll('_', ' ');

/// "PENDING_SALARY_SETUP" → "Pending Salary Setup".
String _titleWords(dynamic v) {
  final s = _s(v);
  if (s.isEmpty) return '';
  return s
      .toLowerCase()
      .split('_')
      .map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1))
      .join(' ');
}

num? _num(dynamic v) {
  if (v == null || v == '') return null;
  if (v is num) return v;
  return num.tryParse(v.toString());
}

final _inrFmt =
    NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);
String _inr(dynamic v) {
  final n = _num(v);
  return n == null ? '—' : _inrFmt.format(n);
}

/// 2 → "2", 1.5 → "1.5", 1.255 → "1.26" (leaveDisplay.formatDays).
String _days(dynamic v) {
  final n = _num(v) ?? 0;
  if (n == n.roundToDouble()) return n.toInt().toString();
  return double.parse(n.toStringAsFixed(2)).toString();
}

String _daysLabel(dynamic v) {
  final n = _num(v) ?? 0;
  return '${_days(n)} day${n == 1 ? '' : 's'}';
}

/// April starts the financial year (fyUtils.getCurrentFY).
int _currentFY() {
  final now = DateTime.now();
  return now.month >= 4 ? now.year : now.year - 1;
}

String _fyLabel(int fy) => 'FY $fy–${(fy + 1).toString().substring(2)}';

List<int> _recentFYs(int count) =>
    List.generate(count, (i) => _currentFY() - i);

List<Map<String, dynamic>> _rowsOf(dynamic v) => v is List
    ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
    : <Map<String, dynamic>>[];

void _snack(String title, String text, {bool ok = true}) {
  Get.snackbar(title, text,
      backgroundColor: ok ? AppColors.success : AppColors.danger,
      colorText: Colors.white,
      snackPosition: SnackPosition.BOTTOM,
      margin: const EdgeInsets.all(12),
      duration: const Duration(seconds: 3));
}

String _err(Object e, String fallback) =>
    SelfServiceApi.errorMessage(e) ?? fallback;

/// Field errors the server sent ({field: message}), if any.
Map<String, String> _fieldErrors(Object e) {
  if (e is DioException) {
    final d = e.response?.data;
    final errors = d is Map ? d['errors'] : null;
    if (errors is Map) {
      return errors.map((k, v) => MapEntry(k.toString(), v.toString()));
    }
  }
  return {};
}

Future<bool> _confirm(String title, String message,
    {String yes = 'OK', bool danger = false}) async {
  final r = await Get.dialog<bool>(AlertDialog(
    title: Text(title),
    content: Text(message),
    actions: [
      TextButton(
          onPressed: () => Get.back(result: false),
          child: const Text('Cancel')),
      TextButton(
        onPressed: () => Get.back(result: true),
        style: danger
            ? TextButton.styleFrom(foregroundColor: AppColors.danger)
            : null,
        child: Text(yes),
      ),
    ],
  ));
  return r == true;
}

// ── look ──────────────────────────────────────────────────────────────────────
BoxDecoration _card(ThemeController t) => BoxDecoration(
    color: t.surface,
    borderRadius: BorderRadius.circular(AppRadius.lg),
    border: Border.all(color: t.border),
    boxShadow: t.cardShadow);

Widget _panel(ThemeController t, List<Widget> children,
        {EdgeInsets padding = const EdgeInsets.all(16)}) =>
    Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: padding,
      decoration: _card(t),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: children),
    );

Widget _heading(ThemeController t, String text, {Widget? trailing}) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(children: [
        Expanded(
            child: Text(text,
                style:
                    AppTextStyles.headingSmall.copyWith(color: t.textPrimary))),
        if (trailing != null) trailing,
      ]),
    );

/// label on the left, value (text or widget) on the right — "—" when empty.
Widget _field(ThemeController t, String label, dynamic value) {
  Widget v;
  if (value is Widget) {
    v = value;
  } else {
    final s = _s(value);
    v = Text(s.isEmpty ? '—' : s,
        style: AppTextStyles.bodySmall
            .copyWith(color: t.textPrimary, fontWeight: FontWeight.w500));
  }
  return Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(
          width: 128,
          child: Text(label,
              style: AppTextStyles.caption.copyWith(color: t.textTert))),
      Expanded(child: v),
    ]),
  );
}

Widget _pill(String text, Color color) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
          color: color.withOpacity(0.12),
          borderRadius: BorderRadius.circular(100)),
      child: Text(text,
          style: TextStyle(
              color: color, fontSize: 11, fontWeight: FontWeight.w600)),
    );

Widget _note(ThemeController t, String text) =>
    Text(text, style: AppTextStyles.bodySmall.copyWith(color: t.textSec));

/// The pencil toggle on a tab ("Change my bank accounts" ↔ "Done").
Widget _editToggle(bool editing, String label, VoidCallback onTap) =>
    TextButton.icon(
      onPressed: onTap,
      icon: Icon(editing ? Icons.check_rounded : Icons.edit_rounded, size: 16),
      label: Text(editing ? 'Done' : label),
    );

InputDecoration _input(ThemeController t, String label,
        {String? hint, String? helper, String? error, bool enabled = true}) =>
    InputDecoration(
      labelText: label,
      hintText: hint,
      helperText: error == null ? helper : null,
      helperMaxLines: 3,
      errorText: error,
      errorMaxLines: 3,
      isDense: true,
      filled: true,
      fillColor: enabled ? t.surfaceVar : t.border.withOpacity(0.4),
      labelStyle: AppTextStyles.bodySmall.copyWith(color: t.textSec),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
          borderSide: BorderSide(color: t.border)),
      enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
          borderSide: BorderSide(color: t.border)),
      disabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
          borderSide: BorderSide(color: t.border)),
    );

Widget _primaryButton(String label, bool busy, VoidCallback? onTap) =>
    ElevatedButton(
      onPressed: busy ? null : onTap,
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.accent,
        foregroundColor: Colors.white,
        elevation: 0,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md)),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      ),
      child: busy
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                  strokeWidth: 2, color: Colors.white))
          : Text(label),
    );

/// Capitals as you type (the portal's name boxes keep names in capitals).
class _UpperCase extends TextInputFormatter {
  final bool noSpaces;
  const _UpperCase({this.noSpaces = false});
  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    var text = newValue.text.toUpperCase();
    if (noSpaces) text = text.replaceAll(RegExp(r'\s'), '');
    final offset = newValue.selection.baseOffset.clamp(0, text.length).toInt();
    return TextEditingValue(
        text: text, selection: TextSelection.collapsed(offset: offset));
  }
}

String _tidyName(String v) =>
    v.replaceAll(RegExp(r'\s+'), ' ').trim().toUpperCase();

final _ifscPattern = RegExp(r'^[A-Z]{4}0[A-Z0-9]{6}$');
final _emailPattern = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

const _relationshipLabels = {
  'FATHER': 'Father',
  'MOTHER': 'Mother',
  'SPOUSE': 'Spouse',
  'SON': 'Son',
  'DAUGHTER': 'Daughter',
};

// ═══════════════════════════════════════════════════════════════════════════════
// THE TABS
// ═══════════════════════════════════════════════════════════════════════════════
class MyProfileTabs extends StatefulWidget {
  final MyProfileController me;
  const MyProfileTabs({super.key, required this.me});

  @override
  State<MyProfileTabs> createState() => _MyProfileTabsState();
}

class _MyProfileTabsState extends State<MyProfileTabs> {
  static const _tabs = [
    ('about', 'About me'),
    ('bank', 'My bank and PF'),
    ('documents', 'My documents'),
    ('pay', 'My pay'),
    ('leave', 'My leave'),
    ('attendance', 'My attendance'),
  ];

  String _tab = 'about';
  Set<String> _perms = {};

  @override
  void initState() {
    super.initState();
    _loadPermissions();
  }

  Future<void> _loadPermissions() async {
    try {
      final d = await EmployeeApi().getBootstrap();
      final list = d['permissions'];
      if (list is List && mounted) {
        setState(() => _perms = list.map((e) => e.toString()).toSet());
      }
    } catch (_) {
      // without the list only About and Bank show — as the portal does
    }
  }

  bool _has(String p) => _perms.contains(p);

  bool _visible(String id) {
    switch (id) {
      case 'documents':
        return _has('document.self.read') || _has('document.read');
      case 'pay':
        return _has('payroll.self.payslip');
      case 'leave':
        return _has('leave.self.read') || _has('leave.read');
      case 'attendance':
        return _has('attendance.self.read') || _has('attendance.read');
      default:
        return true; // about, bank
    }
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final t = ThemeController.to;
      final me = widget.me;
      final p = me.profile.value;
      if (me.showAccount.value || p == null) return const SizedBox.shrink();
      final id = me.employeeId;
      if (id == null) return const SizedBox.shrink();
      final tabs = _tabs.where((e) => _visible(e.$1)).toList();
      final current = tabs.any((e) => e.$1 == _tab) ? _tab : 'about';

      Widget body;
      switch (current) {
        case 'bank':
          body = _BankTab(
              key: const ValueKey('bank'),
              profile: p,
              employeeId: id,
              holder: me.fullName);
          break;
        case 'documents':
          body = _DocumentsTab(key: const ValueKey('docs'), employeeId: id);
          break;
        case 'pay':
          body = _PayTab(key: const ValueKey('pay'), employeeId: id);
          break;
        case 'leave':
          body = _LeaveTab(key: const ValueKey('leave'), employeeId: id);
          break;
        case 'attendance':
          body = _AttendanceTab(key: const ValueKey('att'), employeeId: id);
          break;
        default:
          body = _AboutTab(
              key: const ValueKey('about'), profile: p, employeeId: id, me: me);
      }

      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // "Your profile" — the portal's teal band
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: const Color(0xFF0D9488).withOpacity(0.08),
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: const Color(0xFF0D9488).withOpacity(0.3)),
          ),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Your profile',
                style: AppTextStyles.label.copyWith(
                    color: const Color(0xFF0D9488),
                    fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(
                'Everything here is about you. Change what you may with Edit '
                'my details, or the pencil on a tab.',
                style: AppTextStyles.caption.copyWith(color: t.textSec)),
          ]),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final tab in tabs)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: GestureDetector(
                    onTap: () => setState(() => _tab = tab.$1),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 8),
                      decoration: BoxDecoration(
                        color: current == tab.$1 ? AppColors.accent : t.surface,
                        borderRadius: BorderRadius.circular(100),
                        border: Border.all(
                            color: current == tab.$1
                                ? AppColors.accent
                                : t.border),
                      ),
                      child: Text(tab.$2,
                          style: AppTextStyles.label.copyWith(
                              color: current == tab.$1
                                  ? Colors.white
                                  : t.textPrimary,
                              fontWeight: FontWeight.w600)),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        body,
      ]);
    });
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// ABOUT ME — EmployeeBasicTab (selfService) + Your ID card
// ═══════════════════════════════════════════════════════════════════════════════
class _AboutTab extends StatelessWidget {
  final Map<String, dynamic> profile;
  final int employeeId;
  final MyProfileController me;
  const _AboutTab(
      {super.key,
      required this.profile,
      required this.employeeId,
      required this.me});

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final e = profile;
    final family = _rowsOf(e['familyMembers']);
    final contacts = _rowsOf(e['emergencyContacts']);
    final emergency = <Map<String, String>>[
      for (final m in family.where((m) => m['isEmergencyContact'] == true))
        {
          'name': _s(m['fullName']),
          'relationship': _relationshipLabels[_s(m['relationship'])] ??
              _s(m['relationship']),
          'phone': _s(m['phone']),
          'email': _s(m['email']),
          'source': 'Family',
        },
      for (final c in contacts)
        {
          'name': _s(c['contactName']),
          'relationship': _s(c['relationship']),
          'phone': _s(c['phone']),
          'email': _s(c['email']),
          'source': 'Contacts',
        },
    ];

    final placement = e['placementDetails'];
    final status = _s(e['status']);

    return Column(children: [
      if (placement is Map)
        _PlacementBlock(placement: Map<String, dynamic>.from(placement)),

      // ── Personal Information ──
      _panel(t, [
        _heading(t, 'Personal Information'),
        _field(t, 'Full Name', e['fullName']),
        _field(t, 'Email', e['email']),
        _field(t, 'Mobile', e['phone'] ?? e['mobileNumber']),
        _field(t, 'Second Mobile', e['secondaryPhone']),
        _field(t, 'Date of Birth', _date(e['dateOfBirth'])),
        _field(t, 'Gender', _spaced(e['gender'])),
        _field(t, 'Marital Status', _spaced(e['maritalStatus'])),
        _field(t, 'Blood Group', e['bloodGroup']),
        _field(t, "Father's / Husband's Name", e['fatherHusbandName']),
        _field(t, "Mother's Name", e['motherName']),
        if (e['casteVisible'] == true)
          _field(t, 'Caste / Community', e['caste']),
      ]),

      // ── Address ──
      _panel(t, [
        _heading(t, 'Address'),
        _field(t, 'Permanent Address', e['permanentAddress']),
        _field(t, 'Current Address', e['currentAddress']),
      ]),

      // ── Family Members ──
      _panel(t, [
        _heading(t, 'Family Members'),
        if (family.isEmpty)
          _note(t,
              'You have no family members on file. HR adds them to your record.')
        else
          for (final m in family) _familyRow(t, m),
      ]),

      // ── Emergency Contacts ──
      _panel(t, [
        _heading(t, 'Emergency Contacts'),
        if (emergency.isEmpty)
          _note(t,
              'You have no emergency contacts on file. Add one with Edit my details.')
        else
          for (final c in emergency) _emergencyRow(t, c),
      ]),

      // ── Employment Details ──
      _panel(t, [
        _heading(t, 'Employment Details'),
        _field(t, 'System Code', _orNull(e['employeeCode']) ?? '—'),
        _field(t, 'Custom Code', e['customCode']),
        _field(t, 'Department', e['departmentName'] ?? e['department']),
        _field(t, 'Branch', e['branchName']),
        _field(t, 'Employment Type', _spaced(e['employmentType'])),
        _field(t, 'Status', _titleWords(e['status'])),
        _field(t, 'Joining Date', _date(e['joiningDate'])),
        _field(t, 'Confirmation Date', _date(e['confirmationDate'])),
        if (_orNull(e['lastWorkingDay']) != null ||
            _orNull(e['terminationDate']) != null ||
            _orNull(e['exitDate']) != null)
          _field(t, 'Last working day', _lastWorkingDay(t, e)),
      ]),

      // ── Statutory Information ──
      _panel(t, [
        _heading(t, 'Statutory Information'),
        _field(t, 'PAN', e['pan']),
        _field(t, 'UAN', e['uan']),
        _field(
            t,
            'Aadhaar',
            _orNull(e['aadhaarLast4']) != null
                ? Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                        _AadhaarReveal(
                            last4: _s(e['aadhaarLast4']),
                            employeeId: employeeId),
                        _verificationBadge(e['aadhaarVerified'] == true,
                            _date(e['aadhaarVerifiedAt'])),
                      ])
                : (_s(e['aadhaarNumber']).length >= 4
                    ? 'XXXX-XXXX-${_s(e['aadhaarNumber']).substring(_s(e['aadhaarNumber']).length - 4)}'
                    : null)),
        _field(t, 'PF Account Number', e['pfAccountNumber']),
        _field(t, 'ESIC Number', e['esicNumber'] ?? e['esiNumber']),
      ]),

      // ── Your ID card ──
      _panel(t, [
        _heading(t, 'Your ID card'),
        if (status == 'ACTIVE')
          _IdCardDownload(profile: e, employeeId: employeeId)
        else
          _note(
              t, 'Your ID card appears here once you are an active employee.'),
      ]),
    ]);
  }

  Widget _familyRow(ThemeController t, Map<String, dynamic> m) {
    final meta = <String>[
      if (_orNull(m['dateOfBirth']) != null) 'DOB · ${_date(m['dateOfBirth'])}',
      if (_orNull(m['occupation']) != null) _s(m['occupation']),
      if (_orNull(m['phone']) != null) '📞 ${_s(m['phone'])}',
      if (_orNull(m['email']) != null) '✉ ${_s(m['email'])}',
    ];
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
          color: t.surfaceVar,
          borderRadius: BorderRadius.circular(AppRadius.md)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                  _relationshipLabels[_s(m['relationship'])] ??
                      _s(m['relationship']),
                  style: AppTextStyles.caption.copyWith(
                      color: AppColors.accent, fontWeight: FontWeight.w600)),
              Text(_s(m['fullName']),
                  style: AppTextStyles.bodySmall.copyWith(
                      color: t.textPrimary, fontWeight: FontWeight.w600)),
              if (m['isDependent'] == true) _pill('Dependent', AppColors.info),
              if (m['isEmergencyContact'] == true)
                _pill('Emergency', AppColors.danger),
              if (m['isNominee'] == true) _pill('Nominee', AppColors.success),
            ]),
        const SizedBox(height: 4),
        meta.isEmpty
            ? Text('No additional details',
                style: AppTextStyles.caption
                    .copyWith(color: t.textTert, fontStyle: FontStyle.italic))
            : Text(meta.join(' · '),
                style: AppTextStyles.caption.copyWith(color: t.textSec)),
      ]),
    );
  }

  Widget _emergencyRow(ThemeController t, Map<String, String> c) {
    final meta = [
      if (c['phone']!.isNotEmpty) '📞 ${c['phone']}',
      if (c['email']!.isNotEmpty) '✉ ${c['email']}',
    ];
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
          color: t.surfaceVar,
          borderRadius: BorderRadius.circular(AppRadius.md)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(c['relationship']!.isEmpty ? 'Contact' : c['relationship']!,
                  style: AppTextStyles.caption.copyWith(
                      color: AppColors.accent, fontWeight: FontWeight.w600)),
              Text(c['name']!.isEmpty ? '—' : c['name']!,
                  style: AppTextStyles.bodySmall.copyWith(
                      color: t.textPrimary, fontWeight: FontWeight.w600)),
              Text('via ${c['source']}',
                  style: AppTextStyles.caption
                      .copyWith(color: t.textTert, fontSize: 11)),
            ]),
        if (meta.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(meta.join(' · '),
              style: AppTextStyles.caption.copyWith(color: t.textSec)),
        ],
      ]),
    );
  }

  Widget _lastWorkingDay(ThemeController t, Map<String, dynamic> e) {
    final recorded = _orNull(e['terminationDate']) ?? _orNull(e['exitDate']);
    final planned = _orNull(e['plannedExitStatus']) != null;
    if (_orNull(e['lastWorkingDay']) == null) {
      return Text('Not recorded — exit recorded on ${_date(recorded)}',
          style: AppTextStyles.bodySmall.copyWith(color: t.textPrimary));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(_date(e['lastWorkingDay']),
          style: AppTextStyles.bodySmall
              .copyWith(color: t.textPrimary, fontWeight: FontWeight.w500)),
      if (recorded != null)
        Text(
            planned
                ? 'Planned — recorded on ${_date(recorded)}'
                : 'Exit recorded on ${_date(recorded)}',
            style: AppTextStyles.caption.copyWith(color: t.textSec)),
    ]);
  }
}

Widget _verificationBadge(bool verified, String verifiedOn) => verified
    ? _pill(verifiedOn.isEmpty ? 'Verified' : 'Verified · $verifiedOn',
        AppColors.success)
    : _pill('Not verified', AppColors.textTertiary);

/// Placement — PlacementBlock.jsx.
class _PlacementBlock extends StatelessWidget {
  final Map<String, dynamic> placement;
  const _PlacementBlock({required this.placement});

  static const _labels = {
    'PENDING_APPROVAL': 'Pending approval',
    'LAST_PLACEMENT': 'Last placement',
    'NOT_PLACED': 'Not placed',
  };

  String? _withCode(String name, String code) {
    if (name.isEmpty && code.isEmpty) return null;
    if (code.isEmpty) return name;
    return name.isNotEmpty ? '$name ($code)' : code;
  }

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final p = placement;
    final kind = _s(p['kind']);
    final placed = kind != 'NOT_PLACED';
    final address = [p['address'], p['city'], p['state']]
        .map(_s)
        .where((x) => x.isNotEmpty)
        .join(', ');
    final branchName = _s(p['branchName']);
    final branchCode = _s(p['branchCode']);
    final clientBranch = _s(p['clientBranchCode']);
    String branch = '—';
    if (branchName.isNotEmpty || branchCode.isNotEmpty) {
      branch = branchName.isEmpty ? '—' : branchName;
      if (branchCode.isNotEmpty) branch += ' · $branchCode';
      if (clientBranch.isNotEmpty) branch += ' · Client code $clientBranch';
      if (p['branchDeleted'] == true) branch += ' (branch deleted)';
    }
    return _panel(t, [
      _heading(t, 'Placement',
          trailing: _labels[kind] == null
              ? null
              : _pill(_labels[kind]!, AppColors.accent)),
      _field(t, 'Employer', _orNull(p['employerName']) ?? '—'),
      if (placed) ...[
        _field(
            t,
            'Client company',
            _withCode(_s(p['clientCompanyName']), _s(p['clientCompanyCode'])) ??
                '—'),
        _field(t, 'Branch', branch),
        _field(t, 'Address', address.isEmpty ? '—' : address),
        if (p['detailsAvailable'] == false)
          _note(t, 'The company and branch details cannot be shown right now.'),
      ],
    ]);
  }
}

/// AadhaarReveal — masked; "View full" reads it (audited), "Hide" masks again.
class _AadhaarReveal extends StatefulWidget {
  final String last4;
  final int employeeId;
  const _AadhaarReveal({required this.last4, required this.employeeId});

  @override
  State<_AadhaarReveal> createState() => _AadhaarRevealState();
}

class _AadhaarRevealState extends State<_AadhaarReveal> {
  String? _full;
  bool _busy = false;
  String? _error;

  Future<void> _reveal() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final a = await SelfServiceApi().revealAadhaar(widget.employeeId);
      if (!mounted) return;
      setState(() {
        _full = a;
        if (a == null) _error = 'No Aadhaar on file.';
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not reveal Aadhaar.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _grouped(String a) {
    final d = a.replaceAll(RegExp(r'\D'), '');
    if (d.length != 12) return a;
    return '${d.substring(0, 4)} ${d.substring(4, 8)} ${d.substring(8)}';
  }

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final text = _full != null ? _grouped(_full!) : 'XXXX-XXXX-${widget.last4}';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(mainAxisSize: MainAxisSize.min, children: [
        Text(text,
            style: AppTextStyles.bodySmall.copyWith(
                color: t.textPrimary,
                fontWeight: FontWeight.w500,
                fontFeatures: const [FontFeature.tabularFigures()])),
        const SizedBox(width: 6),
        _busy
            ? const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2))
            : GestureDetector(
                onTap: _full != null
                    ? () => setState(() => _full = null)
                    : _reveal,
                child: Text(_full != null ? 'Hide' : 'View full',
                    style: AppTextStyles.caption.copyWith(
                        color: AppColors.accent, fontWeight: FontWeight.w600)),
              ),
      ]),
      if (_error != null)
        Text(_error!,
            style: AppTextStyles.caption.copyWith(color: AppColors.danger)),
    ]);
  }
}

/// "Your ID card" — Download ID Card (GET /employees/{id}/id-card, a PDF).
class _IdCardDownload extends StatefulWidget {
  final Map<String, dynamic> profile;
  final int employeeId;
  const _IdCardDownload({required this.profile, required this.employeeId});

  @override
  State<_IdCardDownload> createState() => _IdCardDownloadState();
}

class _IdCardDownloadState extends State<_IdCardDownload> {
  bool _busy = false;
  String? _error;

  String get _code => _s(widget.profile['employeeCode']);

  bool get _hasPhoto =>
      _orNull(widget.profile['profilePhotoUrl'] ??
          widget.profile['profilePictureUrl']) !=
      null;

  Future<void> _download() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final bytes = await SelfServiceApi().downloadIdCard(widget.employeeId);
      final where =
          await saveDownloadedFile(bytes, 'employee-id-card-$_code.pdf');
      if (where != null) {
        _snack('ID card',
            where.isEmpty ? 'ID card downloaded.' : 'ID card saved.');
      }
    } catch (e) {
      final code = e is DioException ? e.response?.statusCode : null;
      final msg = SelfServiceApi.errorMessage(e) ??
          ((code == 400 || code == 422)
              ? 'Please add the employee photo before downloading the ID card.'
              : 'Could not download the ID card.');
      if (mounted) setState(() => _error = msg);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    if (_code.isEmpty) {
      return _note(
          t,
          'An ID card is available once the employee has a code — it is given '
          'when the onboarding is approved.');
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _note(
          t, 'Your ID card ($_code) — the card shown at the top of this page.'),
      const SizedBox(height: 10),
      ElevatedButton.icon(
        onPressed: _busy ? null : _download,
        icon: _busy
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: Colors.white))
            : const Icon(Icons.download_rounded, size: 18),
        label: const Text('Download ID Card'),
        style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.accent,
            foregroundColor: Colors.white,
            elevation: 0,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.md))),
      ),
      if (_error != null) ...[
        const SizedBox(height: 6),
        Text(_error!,
            style: AppTextStyles.caption.copyWith(color: AppColors.danger)),
      ],
      if (!_hasPhoto) ...[
        const SizedBox(height: 6),
        Text('This employee has no photo yet. Add one to download the ID card.',
            style: AppTextStyles.caption.copyWith(color: AppColors.warning)),
      ],
    ]);
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// MY BANK AND PF — EmployeeBankTab (selfService)
//   view: your accounts + Tax & Statutory IDs
//   "Change my bank accounts": Edit on each account (the number is not changed
//   on your own profile — a different account is added) and Add bank account.
//   Nothing is deleted here — an account that must go is removed by HR.
// ═══════════════════════════════════════════════════════════════════════════════
class _BankTab extends StatefulWidget {
  final Map<String, dynamic> profile;
  final int employeeId;
  final String holder;
  const _BankTab(
      {super.key,
      required this.profile,
      required this.employeeId,
      required this.holder});

  @override
  State<_BankTab> createState() => _BankTabState();
}

class _BankTabState extends State<_BankTab> {
  late List<Map<String, dynamic>> _accounts;
  bool _editing = false;
  bool _adding = false;
  dynamic _editingId;

  @override
  void initState() {
    super.initState();
    _accounts = _rowsOf(widget.profile['bankAccounts']);
  }

  @override
  void didUpdateWidget(covariant _BankTab old) {
    super.didUpdateWidget(old);
    // your profile was read again (e.g. after Edit my details)
    if (!identical(
        old.profile['bankAccounts'], widget.profile['bankAccounts'])) {
      _accounts = _rowsOf(widget.profile['bankAccounts']);
    }
  }

  Future<void> _refresh() async {
    try {
      final list = await SelfServiceApi().listBankAccounts(widget.employeeId);
      if (mounted) setState(() => _accounts = list);
    } catch (_) {}
  }

  Future<void> _toggle() async {
    if (_editing &&
        (_adding || _editingId != null) &&
        !await _confirm(
            'Discard changes?', 'Discard the bank details you have not saved?',
            yes: 'Discard')) {
      return;
    }
    setState(() {
      _editing = !_editing;
      _adding = false;
      _editingId = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final e = widget.profile;
    return Column(children: [
      _panel(t, [
        _heading(t, 'Bank Accounts',
            trailing:
                _editToggle(_editing, 'Change my bank accounts', _toggle)),
        if (_accounts.isEmpty)
          _note(
              t,
              _editing
                  ? 'No bank account has been added yet. Use Add bank account to add the first one.'
                  : 'You have no bank account on file yet.')
        else
          for (final a in _accounts)
            if (_editing && _editingId != null && a['id'] == _editingId)
              BankAccountForm(
                key: ValueKey('edit-${a['id']}'),
                employeeId: widget.employeeId,
                existing: a,
                defaultHolder: widget.holder,
                title: 'Edit bank account',
                showNumberWhenEditing: false,
                onSaved: (_) {
                  setState(() => _editingId = null);
                  _refresh();
                },
                onCancel: () => setState(() => _editingId = null),
              )
            else
              _AccountCard(
                account: a,
                editable: _editing,
                onEdit: () => setState(() {
                  _editingId = a['id'];
                }),
              ),
        if (_editing) ...[
          const SizedBox(height: 4),
          if (_adding)
            BankAccountForm(
              key: const ValueKey('add'),
              employeeId: widget.employeeId,
              defaultHolder: widget.holder,
              title: _accounts.isNotEmpty
                  ? 'Add Another Bank Account'
                  : 'Add Bank Account',
              onSaved: (_) {
                setState(() => _adding = false);
                _refresh();
              },
              onCancel: () => setState(() => _adding = false),
            )
          else
            Align(
              alignment: Alignment.centerRight,
              child: _primaryButton('Add bank account', false,
                  () => setState(() => _adding = true)),
            ),
        ],
      ]),
      _panel(t, [
        _heading(t, 'Tax & Statutory IDs'),
        _field(t, 'PAN', e['pan']),
        _field(t, 'UAN (PF)', e['uan']),
        _field(t, 'ESI Number', e['esicNumber']),
        _field(t, 'ESIC Unit', e['esicUnit']),
        _field(t, 'PF Account #', e['pfAccountNumber']),
      ]),
    ]);
  }
}

class _AccountCard extends StatelessWidget {
  final Map<String, dynamic> account;
  final bool editable;
  final VoidCallback onEdit;
  const _AccountCard(
      {required this.account, required this.editable, required this.onEdit});

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final a = account;
    final number =
        _orNull(a['accountNumber']) ?? _orNull(a['accountNumberMasked']) ?? '—';
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: t.surfaceVar,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: t.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Text(_orNull(a['bankName']) ?? '—',
                style: AppTextStyles.bodyMedium.copyWith(
                    color: t.textPrimary, fontWeight: FontWeight.w600)),
          ),
          if (a['isPrimary'] == true) _pill('Primary', AppColors.accent),
        ]),
        const SizedBox(height: 8),
        _field(t, 'Account holder', a['accountHolderName']),
        _field(t, 'Account number', number),
        _field(t, 'IFSC', a['ifscCode']),
        _field(t, 'Type', a['accountType']),
        _field(
            t,
            'Verification',
            Align(
                alignment: Alignment.centerLeft,
                child: _verificationBadge(a['isVerified'] == true, ''))),
        if (editable)
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(onPressed: onEdit, child: const Text('Edit')),
          ),
      ]),
    );
  }
}

/// Add / edit one bank account — the forms of EmployeeBankTab and Edit
/// Profile. IFSC first: when it is a whole IFSC the directory fills Bank name
/// and Branch name (GET /verifications/ifsc/{ifsc}).
class BankAccountForm extends StatefulWidget {
  final int employeeId;
  final Map<String, dynamic>? existing;
  final String defaultHolder;
  final String title;

  /// Editing: show the number greyed out ("cannot be changed") — Edit Profile;
  /// false leaves it out — the My bank tab.
  final bool showNumberWhenEditing;
  final ValueChanged<Map<String, dynamic>> onSaved;
  final VoidCallback? onCancel;

  const BankAccountForm({
    super.key,
    required this.employeeId,
    this.existing,
    required this.defaultHolder,
    required this.title,
    this.showNumberWhenEditing = true,
    required this.onSaved,
    this.onCancel,
  });

  @override
  State<BankAccountForm> createState() => _BankAccountFormState();
}

class _BankAccountFormState extends State<BankAccountForm> {
  final _holder = TextEditingController();
  final _number = TextEditingController();
  final _ifsc = TextEditingController();
  final _bank = TextEditingController();
  final _branch = TextEditingController();
  String _type = 'SAVINGS';
  bool _primary = false;
  bool _saving = false;
  Map<String, String> _errors = {};

  String _lookupState =
      'idle'; // idle · checking · found · notFound · unavailable
  String _lookupText = '';
  String _looked = '';

  bool get _isEdit => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final a = widget.existing;
    if (a != null) {
      _holder.text = _s(a['accountHolderName']);
      _number.text =
          _orNull(a['accountNumber']) ?? _s(a['accountNumberMasked']);
      _ifsc.text = _s(a['ifscCode']);
      _bank.text = _s(a['bankName']);
      _branch.text = _s(a['branchName']);
      final type = _s(a['accountType']);
      _type = const ['SAVINGS', 'CURRENT', 'SALARY'].contains(type)
          ? type
          : 'SAVINGS';
      _primary = a['isPrimary'] == true;
      _looked = _ifsc.text; // already on file — no lookup until it changes
    } else {
      _holder.text = widget.defaultHolder.toUpperCase();
    }
  }

  @override
  void dispose() {
    for (final c in [_holder, _number, _ifsc, _bank, _branch]) {
      c.dispose();
    }
    super.dispose();
  }

  void _onIfsc(String v) {
    final code = v.trim().toUpperCase();
    if (!_ifscPattern.hasMatch(code)) {
      if (_lookupState != 'idle') setState(() => _lookupState = 'idle');
      return;
    }
    if (code == _looked) return;
    _lookup(code);
  }

  Future<void> _lookup(String code) async {
    _looked = code;
    setState(() => _lookupState = 'checking');
    try {
      final d = await SelfServiceApi().lookupIfsc(code);
      if (!mounted || _looked != code) return;
      if (d.isEmpty) {
        setState(() => _lookupState = 'notFound');
        return;
      }
      final bank = _s(d['bankName']).isNotEmpty
          ? _s(d['bankName'])
          : (_s(d['bankCode']).isNotEmpty ? _s(d['bankCode']) : 'Bank');
      final place = [d['branchName'], d['city']]
          .map(_s)
          .where((x) => x.isNotEmpty)
          .join(', ');
      final branch = [
        if (place.isNotEmpty) place,
        if (_s(d['state']).isNotEmpty) '(${_s(d['state'])})',
      ].join(' ');
      setState(() {
        if (_s(d['bankName']).isNotEmpty) _bank.text = _s(d['bankName']);
        if (_s(d['branchName']).isNotEmpty) _branch.text = _s(d['branchName']);
        _lookupState = 'found';
        _lookupText = '$bank${branch.isNotEmpty ? ' · $branch' : ''} — branch '
            'details from the IFSC directory; the account itself is not verified.';
      });
    } on DioException catch (e) {
      if (!mounted || _looked != code) return;
      setState(() => _lookupState =
          e.response?.statusCode == 404 ? 'notFound' : 'unavailable');
    } catch (_) {
      if (mounted && _looked == code) {
        setState(() => _lookupState = 'unavailable');
      }
    }
  }

  Map<String, String> _validate() {
    final e = <String, String>{};
    if (_tidyName(_holder.text).length < 2) {
      e['accountHolderName'] = 'Account holder name is required';
    }
    if (!_isEdit) {
      final n = _number.text.trim();
      if (n.isEmpty) {
        e['accountNumber'] = 'Account number is required';
      } else if (!RegExp(r'^\d{9,18}$').hasMatch(n)) {
        e['accountNumber'] = 'Account number must be 9–18 digits';
      }
    }
    final ifsc = _ifsc.text.trim().toUpperCase();
    if (ifsc.isEmpty) {
      e['ifscCode'] = 'IFSC code is required';
    } else if (!_ifscPattern.hasMatch(ifsc)) {
      e['ifscCode'] = 'Invalid IFSC code (e.g. SBIN0001234)';
    }
    if (_bank.text.trim().length < 2) e['bankName'] = 'Bank name is required';
    return e;
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    final problems = _validate();
    setState(() => _errors = problems);
    if (problems.isNotEmpty) return;
    setState(() => _saving = true);
    final api = SelfServiceApi();
    final payload = <String, dynamic>{
      'accountHolderName': _tidyName(_holder.text),
      'bankName': _bank.text.replaceAll(RegExp(r'\s+'), ' ').trim(),
      'ifscCode': _ifsc.text.trim().toUpperCase(),
      'branchName': _branch.text.trim().isEmpty ? null : _branch.text.trim(),
      'accountType': _type,
      'isPrimary': _primary,
    };
    try {
      Map<String, dynamic> saved;
      if (_isEdit) {
        final id = _intOf(widget.existing!['id']);
        saved =
            await api.updateBankAccount(widget.employeeId, id ?? 0, payload);
        _snack('Saved', 'Bank account updated.');
      } else {
        payload['accountNumber'] = _number.text.trim();
        saved = await api.addBankAccount(widget.employeeId, payload);
        _snack('Saved', 'Bank account added.');
      }
      if (!mounted) return;
      setState(() => _saving = false);
      widget.onSaved(saved);
    } catch (err) {
      if (!mounted) return;
      final fields = _fieldErrors(err);
      setState(() {
        _saving = false;
        _errors = fields;
      });
      if (fields.isEmpty) {
        _snack(
            'Bank account',
            _err(
                err,
                _isEdit
                    ? 'Failed to update bank account.'
                    : 'Failed to add bank account.'),
            ok: false);
      }
    }
  }

  Widget _lookupHint(ThemeController t) {
    switch (_lookupState) {
      case 'checking':
        return Text('Looking up IFSC…',
            style: AppTextStyles.caption.copyWith(color: t.textSec));
      case 'found':
        return Text(_lookupText,
            style: AppTextStyles.caption.copyWith(color: t.textSec));
      case 'notFound':
        return Text('No bank branch was found for this IFSC — check the code.',
            style: AppTextStyles.caption.copyWith(color: AppColors.warning));
      case 'unavailable':
        return Text(
            'IFSC lookup is unavailable right now — enter the bank and branch yourself.',
            style: AppTextStyles.caption.copyWith(color: t.textSec));
      default:
        return const SizedBox.shrink();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final style = AppTextStyles.bodySmall.copyWith(color: t.textPrimary);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: AppColors.accent.withOpacity(0.04),
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: AppColors.accent.withOpacity(0.3))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(widget.title,
            style: AppTextStyles.bodyMedium
                .copyWith(color: t.textPrimary, fontWeight: FontWeight.w600)),
        const SizedBox(height: 10),
        TextField(
          controller: _holder,
          style: style,
          textCapitalization: TextCapitalization.characters,
          inputFormatters: const [_UpperCase()],
          decoration: _input(t, 'Account holder name *',
              error: _errors['accountHolderName']),
        ),
        const SizedBox(height: 10),
        if (!_isEdit || widget.showNumberWhenEditing) ...[
          TextField(
            controller: _number,
            enabled: !_isEdit,
            style: style,
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(18),
            ],
            decoration: _input(t, 'Account number${_isEdit ? '' : ' *'}',
                hint: '9–18 digits',
                enabled: !_isEdit,
                helper: _isEdit
                    ? 'Account number cannot be changed — add a new account instead.'
                    : null,
                error: _errors['accountNumber']),
          ),
          const SizedBox(height: 10),
        ],
        TextField(
          controller: _ifsc,
          style: style,
          textCapitalization: TextCapitalization.characters,
          inputFormatters: [
            const _UpperCase(noSpaces: true),
            LengthLimitingTextInputFormatter(11),
          ],
          onChanged: _onIfsc,
          decoration: _input(t, 'IFSC code *',
              hint: '11-character IFSC code',
              helper: 'Format: SBIN0001234',
              error: _errors['ifscCode']),
        ),
        const SizedBox(height: 4),
        _lookupHint(t),
        const SizedBox(height: 10),
        TextField(
          controller: _bank,
          style: style,
          textCapitalization: TextCapitalization.words,
          decoration: _input(t, 'Bank name *', error: _errors['bankName']),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _branch,
          style: style,
          decoration: _input(t, 'Branch name',
              helper: 'Optional — filled in from the IFSC when it is found',
              error: _errors['branchName']),
        ),
        const SizedBox(height: 10),
        DropdownButtonFormField<String>(
          value: _type,
          isExpanded: true,
          dropdownColor: t.surface,
          style: style,
          decoration:
              _input(t, 'Account type *', error: _errors['accountType']),
          items: const [
            DropdownMenuItem(value: 'SAVINGS', child: Text('Savings')),
            DropdownMenuItem(value: 'CURRENT', child: Text('Current')),
            DropdownMenuItem(value: 'SALARY', child: Text('Salary')),
          ],
          onChanged: (v) => setState(() => _type = v ?? 'SAVINGS'),
        ),
        CheckboxListTile(
          value: _primary,
          onChanged: (v) => setState(() => _primary = v ?? false),
          dense: true,
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text('Mark as primary account (used for salary)',
              style: AppTextStyles.bodySmall.copyWith(color: t.textPrimary)),
        ),
        if (_isEdit && !widget.showNumberWhenEditing)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
                'Current number: ${_orNull(widget.existing!['accountNumber']) ?? _orNull(widget.existing!['accountNumberMasked']) ?? '—'}',
                style: AppTextStyles.caption.copyWith(color: t.textSec)),
          ),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          if (widget.onCancel != null)
            TextButton(
                onPressed: _saving ? null : widget.onCancel,
                child: const Text('Cancel')),
          const SizedBox(width: 8),
          _primaryButton(
              _isEdit ? 'Save changes' : 'Add account', _saving, _save),
        ]),
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// EDIT PROFILE — Bank Accounts (list with Edit + the add / edit form below)
// ═══════════════════════════════════════════════════════════════════════════════
class BankAccountsEditor extends StatefulWidget {
  final int employeeId;
  final String holder;
  final VoidCallback? onChanged;
  const BankAccountsEditor(
      {super.key,
      required this.employeeId,
      required this.holder,
      this.onChanged});

  @override
  State<BankAccountsEditor> createState() => _BankAccountsEditorState();
}

class _BankAccountsEditorState extends State<BankAccountsEditor> {
  List<Map<String, dynamic>> _accounts = [];
  bool _loading = true;
  Map<String, dynamic>? _editing;
  int _formKey = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final list = await SelfServiceApi().listBankAccounts(widget.employeeId);
      if (mounted) setState(() => _accounts = list);
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    return _panel(t, [
      Text('Bank Accounts',
          style: AppTextStyles.headingSmall.copyWith(color: t.textPrimary)),
      const SizedBox(height: 2),
      Text('Account numbers are stored encrypted and shown here in full.',
          style: AppTextStyles.caption.copyWith(color: t.textSec)),
      const SizedBox(height: 12),
      if (_loading)
        _spinner()
      else if (_accounts.isEmpty)
        _note(t,
            'No bank accounts on file. Add one below — payroll runs need a primary account.')
      else
        for (final a in _accounts)
          _recordRow(
            t,
            title: _s(a['bankName']),
            primary: a['isPrimary'] == true,
            meta: [
              _s(a['accountType']),
              _orNull(a['accountNumber']) ?? _s(a['accountNumberMasked']),
              if (_orNull(a['ifscCode']) != null) 'IFSC ${_s(a['ifscCode'])}',
            ].where((x) => x.isNotEmpty).join(' · '),
            onEdit: () => setState(() {
              _editing = a;
              _formKey++;
            }),
          ),
      const SizedBox(height: 8),
      BankAccountForm(
        key: ValueKey('bank-form-$_formKey'),
        employeeId: widget.employeeId,
        existing: _editing,
        defaultHolder: widget.holder,
        title: _editing != null ? 'Edit Account' : 'Add New Account',
        showNumberWhenEditing: true,
        onSaved: (_) {
          setState(() {
            _editing = null;
            _formKey++;
          });
          _load();
          widget.onChanged?.call();
        },
        onCancel: _editing == null
            ? null
            : () => setState(() {
                  _editing = null;
                  _formKey++;
                }),
      ),
    ]);
  }
}

Widget _recordRow(ThemeController t,
    {required String title,
    required bool primary,
    required String meta,
    required VoidCallback onEdit}) {
  return Container(
    width: double.infinity,
    margin: const EdgeInsets.only(bottom: 8),
    padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
    decoration: BoxDecoration(
        color: t.surfaceVar, borderRadius: BorderRadius.circular(AppRadius.md)),
    child: Row(children: [
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(
              spacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(title.isEmpty ? '—' : title,
                    style: AppTextStyles.bodySmall.copyWith(
                        color: t.textPrimary, fontWeight: FontWeight.w600)),
                if (primary) _pill('Primary', AppColors.accent),
              ]),
          const SizedBox(height: 2),
          Text(meta, style: AppTextStyles.caption.copyWith(color: t.textSec)),
        ]),
      ),
      TextButton(onPressed: onEdit, child: const Text('Edit')),
    ]),
  );
}

// ═══════════════════════════════════════════════════════════════════════════════
// EDIT PROFILE — Emergency Contacts (non-family only)
// ═══════════════════════════════════════════════════════════════════════════════
class EmergencyContactsEditor extends StatefulWidget {
  final int employeeId;
  final VoidCallback? onChanged;
  const EmergencyContactsEditor(
      {super.key, required this.employeeId, this.onChanged});

  @override
  State<EmergencyContactsEditor> createState() =>
      _EmergencyContactsEditorState();
}

class _EmergencyContactsEditorState extends State<EmergencyContactsEditor> {
  List<Map<String, dynamic>> _contacts = [];
  bool _loading = true;
  dynamic _editingId;
  final _name = TextEditingController();
  final _relationship = TextEditingController();
  final _phone = TextEditingController();
  final _email = TextEditingController();
  bool _primary = false;
  bool _saving = false;
  Map<String, String> _errors = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in [_name, _relationship, _phone, _email]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final list =
          await SelfServiceApi().listEmergencyContacts(widget.employeeId);
      if (mounted) setState(() => _contacts = list);
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _startEdit(Map<String, dynamic> c) {
    final digits = _s(c['phone']).replaceAll(RegExp(r'\D'), '');
    setState(() {
      _editingId = c['id'];
      _name.text = _s(c['contactName']);
      _relationship.text = _s(c['relationship']);
      _phone.text =
          digits.length > 10 ? digits.substring(digits.length - 10) : digits;
      _email.text = _s(c['email']);
      _primary = c['isPrimary'] == true;
      _errors = {};
    });
  }

  void _reset() {
    setState(() {
      _editingId = null;
      _name.clear();
      _relationship.clear();
      _phone.clear();
      _email.clear();
      _primary = false;
      _errors = {};
    });
  }

  Map<String, String> _validate() {
    final e = <String, String>{};
    final name = _tidyName(_name.text);
    if (name.isEmpty) {
      e['contactName'] = 'Contact name is required';
    } else if (name.length > 200) {
      e['contactName'] = 'Contact name is too long';
    }
    final rel = _relationship.text.trim();
    if (rel.isEmpty) {
      e['relationship'] = 'Relationship is required';
    } else if (rel.length > 50) {
      e['relationship'] = 'Relationship is too long';
    }
    final phone = _phone.text.trim();
    if (phone.isEmpty) {
      e['phone'] = 'Phone is required';
    } else if (!RegExp(r'^[0-9]{10}$').hasMatch(phone)) {
      e['phone'] = 'Phone must be exactly 10 digits';
    }
    final email = _email.text.trim();
    if (email.isNotEmpty && !_emailPattern.hasMatch(email)) {
      e['email'] = 'Invalid email';
    }
    return e;
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    final problems = _validate();
    setState(() => _errors = problems);
    if (problems.isNotEmpty) return;
    setState(() => _saving = true);
    final payload = {
      'contactName': _tidyName(_name.text),
      'relationship': _relationship.text.trim(),
      'phone': _phone.text.trim(),
      'email':
          _email.text.trim().isEmpty ? null : _email.text.trim().toLowerCase(),
      'isPrimary': _primary,
    };
    final api = SelfServiceApi();
    try {
      final id = _intOf(_editingId);
      if (_editingId != null && id != null) {
        await api.updateEmergencyContact(widget.employeeId, id, payload);
        _snack('Saved', 'Emergency contact updated.');
      } else {
        await api.addEmergencyContact(widget.employeeId, payload);
        _snack('Saved', 'Emergency contact added.');
      }
      if (!mounted) return;
      setState(() => _saving = false);
      _reset();
      await _load();
      widget.onChanged?.call();
    } catch (err) {
      if (!mounted) return;
      final fields = _fieldErrors(err);
      setState(() {
        _saving = false;
        _errors = fields;
      });
      if (fields.isEmpty) {
        _snack(
            'Emergency contact', _err(err, 'Failed to save emergency contact.'),
            ok: false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final style = AppTextStyles.bodySmall.copyWith(color: t.textPrimary);
    return _panel(t, [
      Text('Emergency Contacts',
          style: AppTextStyles.headingSmall.copyWith(color: t.textPrimary)),
      const SizedBox(height: 2),
      Text('Non-family contacts only — for family, use the Family section',
          style: AppTextStyles.caption.copyWith(color: t.textSec)),
      const SizedBox(height: 12),
      Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        margin: const EdgeInsets.only(bottom: 12),
        decoration: BoxDecoration(
          color: AppColors.warningLight,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: AppColors.warning.withOpacity(0.6)),
        ),
        child: Text.rich(TextSpan(
            style: AppTextStyles.caption
                .copyWith(color: AppColors.textPrimary, height: 1.5),
            children: const [
              TextSpan(
                  text: 'Quick rule — ',
                  style: TextStyle(fontWeight: FontWeight.w700)),
              TextSpan(text: 'add only people who are '),
              TextSpan(
                  text: 'not', style: TextStyle(fontStyle: FontStyle.italic)),
              TextSpan(
                  text: ' family here (close friend, neighbour, colleague). '
                      'For parents, spouse, siblings, or children, please ask '
                      'HR to record them in the Family section and tick "Mark '
                      'as emergency contact" on that row. This prevents the '
                      'same person being kept in two places.'),
            ])),
      ),
      if (_loading)
        _spinner()
      else if (_contacts.isEmpty)
        _note(t, 'No emergency contacts on file. Add one below.')
      else
        for (final c in _contacts)
          _recordRow(
            t,
            title: _s(c['contactName']),
            primary: c['isPrimary'] == true,
            meta: [
              _s(c['relationship']),
              _s(c['phone']),
              if (_orNull(c['email']) != null) _s(c['email']),
            ].where((x) => x.isNotEmpty).join(' · '),
            onEdit: () => _startEdit(c),
          ),
      const SizedBox(height: 8),
      Text(_editingId != null ? 'Edit Contact' : 'Add New Contact',
          style: AppTextStyles.bodyMedium
              .copyWith(color: t.textPrimary, fontWeight: FontWeight.w600)),
      const SizedBox(height: 10),
      TextField(
        controller: _name,
        style: style,
        textCapitalization: TextCapitalization.characters,
        inputFormatters: const [_UpperCase()],
        decoration: _input(t, 'Contact Name *', error: _errors['contactName']),
      ),
      const SizedBox(height: 10),
      TextField(
        controller: _relationship,
        style: style,
        textCapitalization: TextCapitalization.words,
        decoration: _input(t, 'Relationship *',
            hint: 'e.g. Spouse, Parent, Sibling',
            error: _errors['relationship']),
      ),
      const SizedBox(height: 10),
      TextField(
        controller: _phone,
        style: style,
        keyboardType: TextInputType.phone,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(10),
        ],
        decoration: _input(t, 'Phone *',
            hint: '10-digit mobile', error: _errors['phone']),
      ),
      const SizedBox(height: 10),
      TextField(
        controller: _email,
        style: style,
        keyboardType: TextInputType.emailAddress,
        decoration: _input(t, 'Email (optional)', error: _errors['email']),
      ),
      CheckboxListTile(
        value: _primary,
        onChanged: (v) => setState(() => _primary = v ?? false),
        dense: true,
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        title: Text('Mark as primary contact (replaces any existing primary)',
            style: AppTextStyles.bodySmall.copyWith(color: t.textPrimary)),
      ),
      Row(mainAxisAlignment: MainAxisAlignment.end, children: [
        if (_editingId != null)
          TextButton(
              onPressed: _saving ? null : _reset, child: const Text('Cancel')),
        const SizedBox(width: 8),
        _primaryButton(_editingId != null ? 'Save contact' : 'Add contact',
            _saving, _save),
      ]),
    ]);
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// MY DOCUMENTS — EmployeeDocumentsTab (selfService)
//   One box per document type. "Add documents" lets you upload into an EMPTY
//   box; a box with a file stays as it is on your own profile (no replace, no
//   remove, no download-all). Tapping a file opens it.
// ═══════════════════════════════════════════════════════════════════════════════
class _DocSlot {
  final String label, category, type, helper;
  const _DocSlot(this.label, this.category, this.type, this.helper);
}

const _docSlots = [
  _DocSlot('Aadhaar Card (Front)', 'IDENTITY', 'AADHAAR_FRONT',
      'Required. Front side — image or PDF.'),
  _DocSlot('Aadhaar Card (Back)', 'IDENTITY', 'AADHAAR_BACK',
      'Required. Back side — image or PDF.'),
  _DocSlot('PAN Card', 'IDENTITY', 'PAN_CARD',
      'Required when PAN number is entered. Image or PDF.'),
  _DocSlot('Bank Proof', 'OTHER', 'BANK_PROOF',
      'Cancelled cheque, bank passbook, or bank statement. Required when bank details are entered.'),
  _DocSlot(
      'Offer Letter', 'EMPLOYMENT', 'OFFER_LETTER', 'Optional. PDF preferred.'),
  _DocSlot('Other Identity Proof', 'IDENTITY', 'OTHER_ID_PROOF',
      'Passport, driving licence, voter ID. Optional alongside Aadhaar.'),
  _DocSlot('Mark Sheet', 'EDUCATION', 'MARK_SHEET',
      'Latest qualifying mark sheet / certificate. Image or PDF.'),
  _DocSlot(
      'Signature', 'OTHER', 'SIGNATURE', 'Specimen signature — image or PDF.'),
];

const int _maxDocBytes = 10 * 1024 * 1024; // DocumentSlot maxSizeMB = 10

String _fileSize(dynamic v) {
  final n = _num(v);
  if (n == null) return '';
  if (n < 1024) return '${n.toInt()} B';
  if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(1)} KB';
  return '${(n / (1024 * 1024)).toStringAsFixed(1)} MB';
}

bool _isImage(Map<String, dynamic> d) {
  final mime = _s(d['mimeType']).toLowerCase();
  if (mime.startsWith('image/')) return true;
  final name = _s(d['originalFilename']).toLowerCase();
  return name.endsWith('.png') ||
      name.endsWith('.jpg') ||
      name.endsWith('.jpeg') ||
      name.endsWith('.webp');
}

/// Open a document: a picture shows here; a PDF (or anything else) is saved
/// to the phone (on the web the browser downloads it).
Future<void> _openDocument(Map<String, dynamic> d) async {
  final id = _intOf(d['id'] ?? d['documentId']);
  if (id == null) return;
  final name = _orNull(d['originalFilename']) ?? 'document';
  if (_isImage(d)) {
    Get.dialog(Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 4, 4),
          child: Row(children: [
            Expanded(
                child: Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.bodyMedium
                        .copyWith(fontWeight: FontWeight.w600))),
            IconButton(
                onPressed: () => Get.back(),
                icon: const Icon(Icons.close_rounded)),
          ]),
        ),
        Flexible(
          child: InteractiveViewer(
            maxScale: 5,
            child: AuthImage(
              url: '/api/v1/documents/$id/download',
              fit: BoxFit.contain,
              placeholder: _spinner(),
              errorWidget: const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('Could not open the document.')),
            ),
          ),
        ),
        const SizedBox(height: 12),
      ]),
    ));
    return;
  }
  try {
    final bytes = await SelfServiceApi().downloadDocument(id);
    final where = await saveDownloadedFile(bytes, name);
    if (where != null) {
      _snack('Document', where.isEmpty ? '$name downloaded.' : '$name saved.');
    }
  } catch (e) {
    _snack('Document',
        _err(e, 'Could not download the document. Please try again.'),
        ok: false);
  }
}

class _DocumentsTab extends StatefulWidget {
  final int employeeId;
  const _DocumentsTab({super.key, required this.employeeId});

  @override
  State<_DocumentsTab> createState() => _DocumentsTabState();
}

class _DocumentsTabState extends State<_DocumentsTab> {
  bool _editing = false;
  bool _busyLoad = true;
  Map<String, Map<String, dynamic>> _slots = {};
  List<Map<String, dynamic>> _others = [];
  String? _busySlot;
  final Map<String, String> _slotErrors = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _busyLoad = true);
    try {
      final docs = await SelfServiceApi().listDocuments(widget.employeeId);
      final types = _docSlots.map((s) => s.type).toSet();
      final map = <String, Map<String, dynamic>>{};
      final rest = <Map<String, dynamic>>[];
      for (final d in docs) {
        final type = _s(d['documentType']);
        if (!types.contains(type)) {
          rest.add(d);
        } else {
          map.putIfAbsent(type, () => d); // newest first
        }
      }
      if (mounted) {
        setState(() {
          _slots = map;
          _others = rest;
        });
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _busyLoad = false);
    }
  }

  Future<void> _upload(_DocSlot slot) async {
    FilePickerResult? picked;
    try {
      picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png'],
        withData: true,
      );
    } catch (_) {
      return;
    }
    final file = picked?.files.single;
    final Uint8List? bytes = file?.bytes;
    if (file == null || bytes == null) return;
    if (bytes.length > _maxDocBytes) {
      setState(() =>
          _slotErrors[slot.type] = 'File "${file.name}" is larger than 10 MB.');
      return;
    }
    final ext = (file.extension ?? '').toLowerCase();
    final mime = ext == 'pdf'
        ? 'application/pdf'
        : (ext == 'png' ? 'image/png' : 'image/jpeg');
    setState(() {
      _busySlot = slot.type;
      _slotErrors.remove(slot.type);
    });
    try {
      final meta = await SelfServiceApi().uploadDocument(
        employeeId: widget.employeeId,
        documentCategory: slot.category,
        documentType: slot.type,
        bytes: bytes,
        filename: file.name,
        mimeType: mime,
      );
      if (!mounted) return;
      setState(() => _slots[slot.type] = {
            'id': meta['id'],
            'originalFilename': meta['originalFilename'] ?? file.name,
            'mimeType': meta['mimeType'] ?? mime,
            'fileSize': meta['fileSize'] ?? bytes.length,
            'documentType': slot.type,
          });
      _snack('Uploaded', '${slot.label} uploaded.');
    } catch (e) {
      final msg = _err(e, 'Could not upload ${slot.label}.');
      if (mounted) setState(() => _slotErrors[slot.type] = msg);
      _snack('Upload', msg, ok: false);
    } finally {
      if (mounted) setState(() => _busySlot = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    return Column(children: [
      _panel(t, [
        _heading(t, 'Documents',
            trailing: _editToggle(_editing, 'Add documents',
                () => setState(() => _editing = !_editing))),
        if (_busyLoad)
          _spinner()
        else
          for (final slot in _docSlots) _slot(t, slot),
      ]),
      if (!_busyLoad && _others.isNotEmpty)
        _panel(t, [
          _heading(t, 'Other documents'),
          for (final d in _others)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
              decoration: BoxDecoration(
                  color: t.surfaceVar,
                  borderRadius: BorderRadius.circular(AppRadius.md)),
              child: Row(children: [
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        GestureDetector(
                          onTap: () => _openDocument(d),
                          child: Text(
                              _orNull(d['originalFilename']) ??
                                  _orNull(d['fileName']) ??
                                  'Document',
                              style: AppTextStyles.bodySmall.copyWith(
                                  color: AppColors.accent,
                                  fontWeight: FontWeight.w600)),
                        ),
                        Text(
                            [
                              _s(d['documentType']),
                              if (_orNull(d['uploadedAt']) != null)
                                'Uploaded ${_date(d['uploadedAt'], 'dd MMM yyyy, hh:mm a')}',
                            ].where((x) => x.isNotEmpty).join(' · '),
                            style: AppTextStyles.caption
                                .copyWith(color: t.textSec)),
                      ]),
                ),
                TextButton(
                    onPressed: () => _openDocument(d),
                    child: const Text('View')),
              ]),
            ),
        ]),
    ]);
  }

  Widget _slot(ThemeController t, _DocSlot slot) {
    final meta = _slots[slot.type];
    final busy = _busySlot == slot.type;
    final error = _slotErrors[slot.type];
    // your own profile: a box that has a file is not changed here
    final canUpload = _editing && meta == null;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: t.surfaceVar,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border:
              Border.all(color: error != null ? AppColors.danger : t.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(slot.label,
            style: AppTextStyles.bodySmall
                .copyWith(color: t.textPrimary, fontWeight: FontWeight.w600)),
        const SizedBox(height: 2),
        Text(slot.helper,
            style: AppTextStyles.caption.copyWith(color: t.textTert)),
        const SizedBox(height: 8),
        if (busy)
          const LinearProgressIndicator(minHeight: 3)
        else if (meta != null)
          GestureDetector(
            onTap: () => _openDocument(meta),
            child: Row(children: [
              Icon(
                  _isImage(meta)
                      ? Icons.image_outlined
                      : Icons.picture_as_pdf_outlined,
                  color: AppColors.accent,
                  size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_orNull(meta['originalFilename']) ?? 'Document',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.bodySmall.copyWith(
                              color: AppColors.accent,
                              fontWeight: FontWeight.w500)),
                      if (_fileSize(meta['fileSize']).isNotEmpty)
                        Text(_fileSize(meta['fileSize']),
                            style: AppTextStyles.caption
                                .copyWith(color: t.textSec)),
                    ]),
              ),
              Text('View',
                  style: AppTextStyles.caption.copyWith(
                      color: AppColors.accent, fontWeight: FontWeight.w600)),
            ]),
          )
        else if (canUpload)
          OutlinedButton.icon(
            onPressed: () => _upload(slot),
            icon: const Icon(Icons.upload_file_rounded, size: 18),
            label: const Text('Upload'),
          )
        else
          Text('Not uploaded',
              style: AppTextStyles.caption.copyWith(color: t.textTert)),
        if (error != null) ...[
          const SizedBox(height: 6),
          Text(error,
              style: AppTextStyles.caption.copyWith(color: AppColors.danger)),
        ],
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// MY PAY — MyPayTab: a financial year's payslips (View Details · Download)
// ═══════════════════════════════════════════════════════════════════════════════
const _runStatusWords = {
  'PENDING': 'Not started',
  'DRAFT': 'Prepared',
  'READY': 'Checked — ready to calculate',
  'PROCESSING': 'Calculating',
  'PROCESSED': 'Calculated — waiting for approval',
  'APPROVED': 'Approved',
  'REJECTED': 'Sent back',
  'FAILED': 'Calculation failed',
  'CANCELLED': 'Cancelled',
};

const _approvalHint = 'Available after approval';

/// A run whose figures are not final yet keeps its download back (null =
/// status unknown → allowed; the server still checks).
bool _gated(dynamic status) {
  final s = _s(status);
  return s.isNotEmpty && s != 'APPROVED';
}

Color _runColor(String s) {
  switch (s) {
    case 'APPROVED':
      return AppColors.success;
    case 'REJECTED':
    case 'FAILED':
    case 'CANCELLED':
      return AppColors.danger;
    case 'PROCESSED':
    case 'PROCESSING':
      return AppColors.warning;
    default:
      return AppColors.info;
  }
}

String _monthLabel(dynamic month, dynamic year) {
  final m = _intOf(month), y = _intOf(year);
  if (m == null || y == null || m < 1 || m > 12) return '—';
  return DateFormat('MMMM yyyy').format(DateTime(y, m));
}

Future<void> _downloadPayslip(int employeeId, int month, int year) async {
  try {
    final bytes =
        await SelfServiceApi().downloadPayslip(employeeId, month, year);
    final where = await saveDownloadedFile(
        bytes, 'Payslip_$year-${month.toString().padLeft(2, '0')}.pdf');
    if (where != null) {
      _snack(
          'Payslip', where.isEmpty ? 'Payslip downloaded.' : 'Payslip saved.');
    }
  } catch (e) {
    _snack('Payslip', _err(e, 'Could not download the payslip.'), ok: false);
  }
}

class _PayTab extends StatefulWidget {
  final int employeeId;
  const _PayTab({super.key, required this.employeeId});

  @override
  State<_PayTab> createState() => _PayTabState();
}

class _PayTabState extends State<_PayTab> {
  int _fy = _currentFY();
  List<Map<String, dynamic>>? _slips;
  String _error = '';
  String? _downloading;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final seq = ++_seq;
    setState(() {
      _slips = null;
      _error = '';
    });
    try {
      final rows = await SelfServiceApi().listPayslips(widget.employeeId, _fy);
      rows.sort((a, b) {
        final y = (_intOf(b['year']) ?? 0).compareTo(_intOf(a['year']) ?? 0);
        return y != 0
            ? y
            : (_intOf(b['month']) ?? 0).compareTo(_intOf(a['month']) ?? 0);
      });
      if (mounted && seq == _seq) setState(() => _slips = rows);
    } catch (e) {
      if (mounted && seq == _seq) {
        setState(() => _error = _err(e, 'Could not read your payslips.'));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final slips = _slips;
    return Column(children: [
      _panel(t, [
        DropdownButtonFormField<int>(
          value: _fy,
          isExpanded: true,
          dropdownColor: t.surface,
          style: AppTextStyles.bodySmall.copyWith(color: t.textPrimary),
          decoration: _input(t, 'Financial year'),
          items: [
            for (final fy in _recentFYs(5))
              DropdownMenuItem(value: fy, child: Text(_fyLabel(fy))),
          ],
          onChanged: (v) {
            if (v == null) return;
            setState(() => _fy = v);
            _load();
          },
        ),
      ]),
      if (_error.isNotEmpty)
        _panel(t, [
          Text(_error,
              style: AppTextStyles.bodySmall.copyWith(color: AppColors.danger))
        ])
      else if (slips == null)
        _spinner()
      else if (slips.isEmpty)
        _panel(t, [
          Text('No payslips for ${_fyLabel(_fy)}',
              style: AppTextStyles.headingSmall.copyWith(color: t.textPrimary)),
          const SizedBox(height: 4),
          _note(t, 'Your payslips appear here once your payroll is processed.'),
        ])
      else
        for (final slip in slips) _slipCard(t, slip),
    ]);
  }

  Widget _slipCard(ThemeController t, Map<String, dynamic> slip) {
    final status = _s(slip['status']);
    final gated = _gated(status);
    final key = '${slip['year']}-${slip['month']}';
    final month = _intOf(slip['month']);
    final year = _intOf(slip['year']);
    Widget amount(String label, String value, {bool strong = false}) =>
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label,
                style: AppTextStyles.caption.copyWith(color: t.textTert)),
            Text(value,
                style: AppTextStyles.bodySmall.copyWith(
                    color: strong ? AppColors.success : t.textPrimary,
                    fontWeight: strong ? FontWeight.w700 : FontWeight.w500)),
          ]),
        );
    return _panel(t, [
      Row(children: [
        Expanded(
          child: Text(_monthLabel(month, year),
              style: AppTextStyles.bodyMedium
                  .copyWith(color: t.textPrimary, fontWeight: FontWeight.w600)),
        ),
        if (status.isNotEmpty)
          Flexible(
              child: _pill(_runStatusWords[status] ?? _titleWords(status),
                  _runColor(status))),
      ]),
      const SizedBox(height: 10),
      Row(children: [
        amount('Gross', _inr(slip['grossSalary'] ?? slip['grossEarnings'])),
        amount('Deductions', _inr(slip['totalDeductions'])),
        amount('Net Pay', _inr(slip['netPay']), strong: true),
      ]),
      const SizedBox(height: 10),
      Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton(
              onPressed: month == null || year == null
                  ? null
                  : () => Get.to(
                      () => PayslipDetailPage(
                          employeeId: widget.employeeId,
                          month: month,
                          year: year),
                      transition: Transition.cupertino),
              child: const Text('View Details'),
            ),
            TextButton(
              onPressed: gated ||
                      _downloading == key ||
                      month == null ||
                      year == null
                  ? null
                  : () async {
                      setState(() => _downloading = key);
                      await _downloadPayslip(widget.employeeId, month, year);
                      if (mounted) setState(() => _downloading = null);
                    },
              child: _downloading == key
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Download'),
            ),
            if (gated)
              Text(_approvalHint,
                  style: AppTextStyles.caption.copyWith(color: t.textTert)),
          ]),
    ]);
  }
}

/// One line of the payslip: label, amount, and its explanation.
class _Line {
  final String label;
  final dynamic amount;
  final String? help;
  const _Line(this.label, this.amount, [this.help]);
}

bool _hasValue(dynamic v) {
  final n = _num(v);
  return n != null && n != 0;
}

String _humanise(String code) {
  final s = code.replaceAll('_', ' ').toLowerCase().trim();
  return s.isEmpty ? '' : s[0].toUpperCase() + s.substring(1);
}

const _componentLabels = {
  'BASIC': 'Basic',
  'DA': 'Dearness allowance (DA)',
  'HRA': 'House rent allowance (HRA)',
  'CONV': 'Conveyance',
  'WASHING': 'Washing allowance',
  'DRESS': 'Dress allowance',
  'SPL': 'Special allowance',
  'MONTHLY_BONUS': 'Monthly bonus',
  'ATTENDANCE_BONUS': 'Attendance bonus',
  'LEAVE_ENCASHMENT': 'Leave encashment',
};

String _componentLabel(String code, Map? labels) {
  final stored = labels?[code];
  if (stored is String && stored.trim().isNotEmpty) return stored;
  return _componentLabels[code] ?? _humanise(code);
}

/// payslipLines.js — buildPayslipLines.
Map<String, dynamic> _payslipLines(Map<String, dynamic> p) {
  final breakdown =
      p['componentBreakdown'] is Map ? p['componentBreakdown'] as Map : {};
  final labels =
      p['componentLabels'] is Map ? p['componentLabels'] as Map : null;
  final earnings = <_Line>[];
  final other = <_Line>[];
  breakdown.forEach((k, raw) {
    final code = k.toString();
    final amount = _num(raw);
    if (amount == null || amount <= 0) return;
    if (code == 'OT') return;
    if (code == 'DAILY_WAGE') {
      final rate = _num(p['dailyRate']);
      final days = _num(p['paidDays']);
      final label = (rate == null || days == null || rate <= 0)
          ? 'Daily wage'
          : 'Daily wage — ₹${NumberFormat('#,##,##0.##', 'en_IN').format(rate)} × '
              '${NumberFormat('#,##,##0.##', 'en_IN').format(days)} day${days == 1 ? '' : 's'}';
      earnings.insert(0,
          _Line(label, raw, 'Paid for each payable day at your rate per day.'));
      return;
    }
    if (code.startsWith('REIMB_')) {
      other.add(_Line('Reimbursement — ${_humanise(code.substring(6))}', raw,
          'Expense reimbursement. Paid in full — not taxed and not counted for PF/ESI.'));
      return;
    }
    if (code.startsWith('OTP_')) {
      other.add(_Line(_humanise(code.substring(4)), raw,
          'A one-off payment included in this month’s pay.'));
      return;
    }
    if (const {'BASIC', 'HRA', 'DA'}.contains(code)) {
      earnings.add(_Line(_componentLabel(code, labels), raw));
      return;
    }
    other.add(_Line(_componentLabel(code, labels), raw));
  });
  final ordered = [...earnings, ...other];
  if (_hasValue(p['otAmount'])) {
    ordered.add(_Line('Overtime', p['otAmount'],
        'Overtime hours, paid at the overtime rate that applies to you (your own, or your branch’s).'));
  }
  if (_hasValue(p['arrearsAmount']) && !breakdown.containsKey('OTP_ARREAR')) {
    ordered.add(_Line('Arrears', p['arrearsAmount'],
        'Back-pay owed from an earlier month, e.g. after a salary revision.'));
  }
  const statutory = [
    [
      'pfEmployee',
      'Provident fund (PF)',
      'Your 12% contribution to your EPF account.'
    ],
    [
      'esicEmployee',
      'ESI',
      'Employees’ State Insurance — medical cover contribution.'
    ],
    [
      'professionalTax',
      'Professional tax',
      'A state tax on employment, deducted monthly.'
    ],
    [
      'lwfEmployee',
      'Labour welfare fund',
      'A small state levy, deducted only in certain months.'
    ],
    [
      'tds',
      'Income tax (TDS)',
      'Tax deducted at source against your annual liability.'
    ],
    [
      'loanRecovery',
      'Loan / advance EMI',
      'This month’s recovery of a company loan or advance.'
    ],
  ];
  final deductions = <_Line>[
    for (final s in statutory)
      if (_hasValue(p[s[0]])) _Line(s[1], p[s[0]], s[2]),
  ];
  breakdown.forEach((k, raw) {
    final code = k.toString();
    final amount = _num(raw);
    if (amount == null || amount >= 0) return;
    if (code == 'LOAN_RECOVERY') return;
    deductions.add(_Line(_componentLabel(code, labels), amount.abs()));
  });
  const employerDefs = [
    [
      'pfEmployer',
      'Provident fund (employer)',
      'Paid by the company on top of your salary — not deducted from your pay.'
    ],
    ['esicEmployer', 'ESI (employer)', 'The company’s ESI contribution.'],
    [
      'gratuityProvision',
      'Gratuity provision',
      'The company’s monthly gratuity accrual for you. Not part of your pay.'
    ],
  ];
  final employer = <_Line>[
    for (final d in employerDefs)
      if (_hasValue(p[d[0]])) _Line(d[1], p[d[0]], d[2]),
  ];
  final tax = <_Line>[
    if (_hasValue(p['fbpExemptMonthly']))
      _Line('Flexi-benefit exemption', p['fbpExemptMonthly'],
          'The part of your flexi-benefit allocation exempt from tax this month. It reduces the tax you pay; it is not extra cash.'),
    if (_hasValue(p['perquisitesMonthly']))
      _Line('Taxable perquisites', p['perquisitesMonthly'],
          'The taxable value of non-cash benefits (car, concessional loan). Taxed, but not paid to you in cash.'),
    if (_hasValue(p['nonTaxableCredits']))
      _Line('Non-taxable payments included', p['nonTaxableCredits'],
          'Reimbursements inside your gross that are not taxed and not counted for PF/ESI.'),
  ];
  final roundOff = p['roundOffAdjustment'] != null
      ? _Line('Rounding adjustment', p['roundOffAdjustment'],
          'Net pay rounded to a whole rupee under your branch’s rounding policy.')
      : null;
  return {
    'earnings': ordered,
    'deductions': deductions,
    'employer': employer,
    'tax': tax,
    'roundOff': roundOff,
  };
}

/// PayslipDetailPage.jsx — one month's payslip.
class PayslipDetailPage extends StatefulWidget {
  final int employeeId, month, year;
  const PayslipDetailPage(
      {super.key,
      required this.employeeId,
      required this.month,
      required this.year});

  @override
  State<PayslipDetailPage> createState() => _PayslipDetailPageState();
}

class _PayslipDetailPageState extends State<PayslipDetailPage> {
  Map<String, dynamic>? _p;
  String _error = '';
  bool _downloading = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await SelfServiceApi()
          .getPayslip(widget.employeeId, widget.month, widget.year);
      if (mounted) setState(() => _p = p);
    } catch (e) {
      if (mounted)
        setState(() => _error = _err(e, 'Could not load the payslip.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final p = _p;
    return Scaffold(
      backgroundColor: t.bg,
      appBar: _backBar(context, t, 'Payslip'),
      body: _error.isNotEmpty
          ? Center(
              child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(_error,
                      textAlign: TextAlign.center,
                      style: AppTextStyles.bodySmall
                          .copyWith(color: AppColors.danger))))
          : p == null
              ? _spinner()
              : _body(t, p),
    );
  }

  Widget _lines(ThemeController t, List<_Line> lines,
      {_Line? total, String empty = '—'}) {
    return Column(children: [
      if (lines.isEmpty)
        Align(alignment: Alignment.centerLeft, child: _note(t, empty)),
      for (final l in lines)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l.label,
                        style: AppTextStyles.bodySmall
                            .copyWith(color: t.textPrimary)),
                    if (l.help != null)
                      Text(l.help!,
                          style: AppTextStyles.caption
                              .copyWith(color: t.textTert, fontSize: 11)),
                  ]),
            ),
            const SizedBox(width: 8),
            Text(_inr(l.amount),
                style: AppTextStyles.bodySmall.copyWith(
                    color: t.textPrimary, fontWeight: FontWeight.w500)),
          ]),
        ),
      if (total != null) ...[
        Divider(color: t.border),
        Row(children: [
          Expanded(
              child: Text(total.label,
                  style: AppTextStyles.bodySmall.copyWith(
                      color: t.textPrimary, fontWeight: FontWeight.w700))),
          Text(_inr(total.amount),
              style: AppTextStyles.bodySmall
                  .copyWith(color: t.textPrimary, fontWeight: FontWeight.w700)),
        ]),
      ],
    ]);
  }

  Widget _body(ThemeController t, Map<String, dynamic> p) {
    final lines = _payslipLines(p);
    final runStatus = _s(p['payrollRunStatus']);
    final gated = _gated(runStatus);
    final att = p['monthAttendance'] is Map
        ? Map<String, dynamic>.from(p['monthAttendance'])
        : null;
    String? d(dynamic v) => v == null || v == '' ? null : _days(v);
    final roundOff = lines['roundOff'] as _Line?;
    final employer = lines['employer'] as List<_Line>;
    final tax = lines['tax'] as List<_Line>;
    final span = p['spanBreakdown'];
    return ListView(padding: const EdgeInsets.all(16), children: [
      _panel(t, [
        Row(children: [
          Expanded(
            child: Text(_orNull(p['employeeName']) ?? 'Payslip',
                style:
                    AppTextStyles.headingMedium.copyWith(color: t.textPrimary)),
          ),
          if (runStatus.isNotEmpty)
            Flexible(
                child: _pill(
                    _runStatusWords[runStatus] ?? _titleWords(runStatus),
                    _runColor(runStatus))),
        ]),
        const SizedBox(height: 4),
        Text(_monthLabel(p['month'] ?? widget.month, p['year'] ?? widget.year),
            style: AppTextStyles.bodySmall.copyWith(color: t.textSec)),
        const SizedBox(height: 10),
        Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ElevatedButton.icon(
                onPressed: gated || _downloading
                    ? null
                    : () async {
                        setState(() => _downloading = true);
                        await _downloadPayslip(
                            widget.employeeId, widget.month, widget.year);
                        if (mounted) setState(() => _downloading = false);
                      },
                icon: _downloading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.download_rounded, size: 18),
                label: const Text('Download PDF'),
                style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.accent,
                    foregroundColor: Colors.white,
                    elevation: 0),
              ),
              if (gated)
                Text(_approvalHint,
                    style: AppTextStyles.caption.copyWith(color: t.textTert)),
            ]),
      ]),
      _panel(t, [
        _heading(t, 'Employee Details'),
        _field(t, 'Name', p['employeeName']),
        _field(t, 'Employee ID', p['employeeCode']),
        _field(t, 'Department', p['department']),
        _field(t, 'PAN', p['panNumber'] ?? p['pan']),
        _field(t, 'Bank Account', p['bankAccountNumber'] ?? p['bankAccount']),
        _field(t, 'Bank IFSC', p['bankIfsc']),
        if (_orNull(p['esicUnit']) != null)
          _field(t, 'ESIC Unit', p['esicUnit']),
        _field(t, 'Pay Period',
            _monthLabel(p['month'] ?? widget.month, p['year'] ?? widget.year)),
        if (_orNull(p['paidFrom']) != null && _orNull(p['paidTo']) != null)
          _field(
              t, 'Paid For', '${_date(p['paidFrom'])} – ${_date(p['paidTo'])}'),
        if (att != null && att['workingDays'] != null) ...[
          _field(t, 'Working Days', _s(att['workingDays'])),
          _field(t, 'Present', d(att['daysPresent'])),
          _field(t, 'Paid Leave', d(att['paidLeaveDays'])),
          _field(t, 'Casual Leave', d(att['casualLeaveDays'])),
          _field(t, 'Paid Days', d(p['paidDays'])),
          _field(t, 'LOP Days', d(p['lopDays'])),
          if ((_num(att['otDays']) ?? 0) > 0)
            _field(t, 'OT Days', d(att['otDays'])),
          _field(t, 'OT Hours', d(att['otHours'])),
          if ((_num(att['daysAboveWorking']) ?? 0) > 0)
            _field(t, 'Above Working Days',
                '${d(att['daysAboveWorking'])} — not paid'),
        ] else ...[
          _field(t, 'Working Days', 'Not kept for this month'),
          _field(t, 'Present Days', d(p['presentDays'])),
          _field(t, 'Paid Days', d(p['paidDays'])),
          _field(t, 'LOP Days', d(p['lopDays'])),
        ],
      ]),
      _panel(t, [
        _heading(t, 'What you earned'),
        _lines(t, lines['earnings'] as List<_Line>,
            total: _Line('Gross pay', p['grossSalary'])),
      ]),
      _panel(t, [
        _heading(t, 'What was deducted'),
        _lines(t, lines['deductions'] as List<_Line>,
            total: _Line('Total deductions', p['totalDeductions'])),
      ]),
      if (roundOff != null)
        _panel(t, [
          _lines(t, [roundOff])
        ]),
      Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
            color: AppColors.success.withOpacity(0.1),
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: AppColors.success.withOpacity(0.35))),
        child: Row(children: [
          Expanded(
              child: Text(span is Map ? 'Net Pay (month total)' : 'Net Pay',
                  style: AppTextStyles.bodyMedium.copyWith(
                      color: t.textPrimary, fontWeight: FontWeight.w600))),
          Text(
              _inr(span is Map
                  ? (span['totalNetPay'] ?? p['netPay'])
                  : p['netPay']),
              style: AppTextStyles.headingMedium
                  .copyWith(color: AppColors.success)),
        ]),
      ),
      if (employer.isNotEmpty)
        _panel(t, [
          _heading(t, 'Paid by the company for you'),
          _note(
              t,
              'These are employer contributions on top of your salary. They are '
              'not deducted from your pay and are not part of your net pay.'),
          const SizedBox(height: 8),
          _lines(t, employer),
        ]),
      if (tax.isNotEmpty)
        _panel(t, [
          _heading(t, 'How your tax was worked out'),
          _lines(t, tax),
        ]),
    ]);
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// MY LEAVE — EmployeeLeaveTab: balances for a financial year, the opening
// notes, and your 10 latest applications
// ═══════════════════════════════════════════════════════════════════════════════
class _LeaveTab extends StatefulWidget {
  final int employeeId;
  const _LeaveTab({super.key, required this.employeeId});

  @override
  State<_LeaveTab> createState() => _LeaveTabState();
}

class _LeaveTabState extends State<_LeaveTab> {
  final _api = SelfServiceApi();
  final _fys = _recentFYs(3);
  late int _fy = _fys.first;
  List<Map<String, dynamic>> _balances = [];
  List<Map<String, dynamic>> _history = [];
  Map<String, dynamic>? _openings;
  Map<String, bool> _paidById = {};
  bool _loadingBal = true;
  bool _loadingHist = true;
  dynamic _historyOf;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _loadBalances();
    _loadHistory();
    _loadTypes();
    _loadOpenings();
  }

  Future<void> _loadBalances() async {
    final seq = ++_seq;
    setState(() {
      _loadingBal = true;
      _balances = [];
    });
    try {
      final rows = await _api.leaveBalances(widget.employeeId, _fy);
      if (mounted && seq == _seq) setState(() => _balances = rows);
    } catch (_) {
    } finally {
      if (mounted && seq == _seq) setState(() => _loadingBal = false);
    }
  }

  Future<void> _loadHistory() async {
    try {
      final rows = await _api.recentLeaveRequests(widget.employeeId);
      if (mounted) setState(() => _history = rows);
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingHist = false);
    }
  }

  Future<void> _loadTypes() async {
    try {
      final rows = await _api.leaveTypes();
      final map = <String, bool>{};
      for (final r in rows) {
        if (r['id'] != null) map[r['id'].toString()] = r['isPaid'] == true;
      }
      if (mounted) setState(() => _paidById = map);
    } catch (_) {}
  }

  Future<void> _loadOpenings() async {
    try {
      final v = await _api.leaveOpenings(widget.employeeId, _currentFY());
      if (mounted) setState(() => _openings = v);
    } catch (_) {
      // the note is extra — the balances stand on their own
    }
  }

  bool? _isPaid(dynamic leaveTypeId) =>
      leaveTypeId == null ? null : _paidById[leaveTypeId.toString()];

  Widget _paidTag(dynamic leaveTypeId) {
    final paid = _isPaid(leaveTypeId);
    if (paid == null) return const SizedBox.shrink();
    return _pill(
        paid ? 'Paid' : 'Unpaid', paid ? AppColors.success : AppColors.warning);
  }

  String _creditMethod(Map<String, dynamic> b) {
    String two(dynamic v) => (_num(v) ?? 0).toStringAsFixed(2);
    if (_s(b['creditMethod']) == 'MONTHLY_ACCRUAL') {
      final from = _orNull(b['accrualFrom']) != null
          ? ' from ${_date(b['accrualFrom'])}'
          : '';
      final perYear = b['accrualDaysPerYear'] != null
          ? ' (${_days(b['accrualDaysPerYear'])} a year)'
          : '';
      return 'Monthly accrual — ${two(b['openingBalance'])} credited so far$from$perYear';
    }
    if (_s(b['creditMethod']) == 'ANNUAL_UPFRONT') return 'Annual upfront';
    return 'Annual upfront (method not set)';
  }

  Color _statusColor(String s) {
    switch (s) {
      case 'APPROVED':
        return AppColors.success;
      case 'REJECTED':
        return AppColors.danger;
      case 'CANCELLED':
        return AppColors.textTertiary;
      default:
        return AppColors.warning;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    return Column(children: [
      _panel(t, [
        DropdownButtonFormField<int>(
          value: _fy,
          isExpanded: true,
          dropdownColor: t.surface,
          style: AppTextStyles.bodySmall.copyWith(color: t.textPrimary),
          decoration: _input(t, 'Financial Year'),
          items: [
            for (final fy in _fys)
              DropdownMenuItem(value: fy, child: Text(_fyLabel(fy))),
          ],
          onChanged: (v) {
            if (v == null) return;
            setState(() => _fy = v);
            _loadBalances();
          },
        ),
      ]),
      _panel(t, [
        _heading(t, 'Leave Balances'),
        if (_loadingBal)
          _spinner()
        else if (_balances.isEmpty) ...[
          Text('No balances found',
              style: AppTextStyles.bodyMedium
                  .copyWith(color: t.textPrimary, fontWeight: FontWeight.w600)),
          _note(t, 'No leave balances configured for ${_fyLabel(_fy)}.'),
        ] else
          for (final b in _balances) _balanceRow(t, b),
        _openingNotes(t),
      ]),
      _panel(t, [
        _heading(t, 'Recent Leave Applications'),
        if (_loadingHist)
          _spinner()
        else if (_history.isEmpty)
          _note(t, 'No leave applications found.')
        else
          for (final l in _history) _historyRow(t, l),
      ]),
    ]);
  }

  Widget _balanceRow(ThemeController t, Map<String, dynamic> b) {
    final available = _num(b['availableDays']) ?? 0;
    Widget cell(String label, dynamic v, {bool highlight = false}) => Expanded(
          child: Column(children: [
            Text(label,
                textAlign: TextAlign.center,
                style: AppTextStyles.caption
                    .copyWith(color: t.textTert, fontSize: 10.5)),
            const SizedBox(height: 2),
            highlight
                ? Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                    decoration: BoxDecoration(
                        color: (available <= 1
                                ? AppColors.danger
                                : AppColors.success)
                            .withOpacity(0.12),
                        borderRadius: BorderRadius.circular(100)),
                    child: Text(_days(v),
                        style: AppTextStyles.bodySmall.copyWith(
                            color: available <= 1
                                ? AppColors.danger
                                : AppColors.success,
                            fontWeight: FontWeight.w700)),
                  )
                : Text(_days(v),
                    style: AppTextStyles.bodySmall.copyWith(
                        color: t.textPrimary, fontWeight: FontWeight.w600)),
          ]),
        );
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: t.surfaceVar,
          borderRadius: BorderRadius.circular(AppRadius.md)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(_s(b['leaveTypeName']),
                  style: AppTextStyles.bodySmall.copyWith(
                      color: t.textPrimary, fontWeight: FontWeight.w600)),
              if (_orNull(b['leaveTypeCode']) != null)
                Text(_s(b['leaveTypeCode']),
                    style: AppTextStyles.caption.copyWith(color: t.textTert)),
              _paidTag(b['leaveTypeId']),
            ]),
        Text(_creditMethod(b),
            style: AppTextStyles.caption
                .copyWith(color: t.textTert, fontSize: 11)),
        const SizedBox(height: 8),
        Row(children: [
          cell('Opening', b['openingBalance']),
          cell('Carry Fwd', b['carryForward']),
          cell('Used', b['usedDays']),
          cell('Pending', b['pendingDays']),
          cell('Available', b['availableDays'], highlight: true),
        ]),
      ]),
    );
  }

  /// LeaveOpeningNotes — only when the server says they are needed.
  Widget _openingNotes(ThemeController t) {
    final v = _openings;
    if (v == null || v['needed'] != true) return const SizedBox.shrink();
    const method = {
      'ANNUAL_UPFRONT': 'Annual upfront',
      'MONTHLY_ACCRUAL': 'Monthly accrual'
    };
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec'
    ];
    final types = _rowsOf(v['types']);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Before Hippo HR — opening balances',
            style: AppTextStyles.bodySmall
                .copyWith(color: t.textPrimary, fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        for (final ty in types) ...[
          Text.rich(TextSpan(
              style: AppTextStyles.caption.copyWith(color: t.textSec),
              children: [
                TextSpan(
                    text: _s(ty['code']),
                    style: TextStyle(
                        color: t.textPrimary, fontWeight: FontWeight.w700)),
                TextSpan(
                    text:
                        ' — ${method[_s(ty['creditMethod'])] ?? 'Method not set (annual)'}'),
                if (_orNull(ty['note']) != null)
                  TextSpan(text: ': ${_s(ty['note'])}'),
              ])),
          if (_rowsOf(ty['credits']).isNotEmpty)
            Text('Credited: ${_credits(ty, months)}',
                style: AppTextStyles.caption.copyWith(color: t.textSec)),
          if (_rowsOf(ty['versions']).isNotEmpty)
            GestureDetector(
              onTap: () => setState(() => _historyOf =
                  _historyOf == ty['leaveTypeId'] ? null : ty['leaveTypeId']),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(
                    _historyOf == ty['leaveTypeId']
                        ? 'Hide history'
                        : 'History',
                    style: AppTextStyles.caption.copyWith(
                        color: AppColors.accent, fontWeight: FontWeight.w600)),
              ),
            ),
          if (_historyOf != null && _historyOf == ty['leaveTypeId'])
            for (final ver in _rowsOf(ty['versions']))
              Padding(
                padding: const EdgeInsets.only(left: 8, bottom: 2),
                child: Text(
                    '• ${_s(ver['balance'])} days as at ${_date(ver['asAtDate'])} '
                    '(${method[_s(ver['creditMethod'])] ?? _s(ver['creditMethod'])}) — '
                    '${ver['current'] == true ? 'current' : 'superseded'}, '
                    '${_s(ver['source']) == 'UPLOAD' ? 'upload' : 'screen'}'
                    '${_orNull(ver['reason']) != null ? ' — ${_s(ver['reason'])}' : ''}',
                    style: AppTextStyles.caption
                        .copyWith(color: t.textSec, fontSize: 11)),
              ),
          const SizedBox(height: 6),
        ],
      ]),
    );
  }

  String _credits(Map<String, dynamic> ty, List<String> months) =>
      _rowsOf(ty['credits']).map((c) {
        final m = _intOf(c['month']) ?? 1;
        return '${months[(m - 1).clamp(0, 11).toInt()]} ${_s(c['year'])} ${_s(c['days'])}';
      }).join(' · ');

  Widget _historyRow(ThemeController t, Map<String, dynamic> l) {
    final status = _s(l['status']);
    final start = _date(l['startDate']);
    final end = _s(l['endDate']).isNotEmpty && l['endDate'] != l['startDate']
        ? ' — ${_date(l['endDate'])}'
        : '';
    final half = l['isHalfDay'] == true
        ? ', ${_s(l['halfDayType']) == 'SECOND_HALF' ? 'second' : 'first'} half'
        : '';
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: t.surfaceVar,
          borderRadius: BorderRadius.circular(AppRadius.md)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(
                spacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(_s(l['leaveTypeName']),
                      style: AppTextStyles.bodySmall.copyWith(
                          color: t.textPrimary, fontWeight: FontWeight.w600)),
                  _paidTag(l['leaveTypeId']),
                ]),
            const SizedBox(height: 2),
            Text('$start$end  (${_daysLabel(l['requestedDays'])}$half)',
                style: AppTextStyles.caption.copyWith(color: t.textSec)),
            if (_orNull(l['reason']) != null)
              Text(_s(l['reason']),
                  style: AppTextStyles.caption.copyWith(color: t.textTert)),
            if (status == 'REJECTED' && _orNull(l['rejectionReason']) != null)
              Text('Rejected: ${_s(l['rejectionReason'])}',
                  style:
                      AppTextStyles.caption.copyWith(color: AppColors.danger)),
            if (status == 'CANCELLED' && _orNull(l['cancelledReason']) != null)
              Text('Cancelled: ${_s(l['cancelledReason'])}',
                  style: AppTextStyles.caption.copyWith(color: t.textSec)),
          ]),
        ),
        const SizedBox(width: 6),
        _pill(_titleWords(status), _statusColor(status)),
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// MY ATTENDANCE — EmployeeAttendanceTab: a month's summary, the payroll
// figures and the daily records
// ═══════════════════════════════════════════════════════════════════════════════
class _AttendanceTab extends StatefulWidget {
  final int employeeId;
  const _AttendanceTab({super.key, required this.employeeId});

  @override
  State<_AttendanceTab> createState() => _AttendanceTabState();
}

class _AttendanceTabState extends State<_AttendanceTab> {
  final _now = DateTime.now();
  late int _month = _now.month;
  late int _year = _now.year;
  Map<String, dynamic>? _summary;
  List<Map<String, dynamic>>? _ledger; // null = failed / not loaded
  bool _busy = true;
  int _seq = 0;

  static const _sourceLabels = {
    'MANUAL': 'Manual',
    'EXCEL_IMPORT': 'Excel import',
    'MACHINE_IMPORT': 'Machine import',
    'LEAVE': 'From leave',
    'SYSTEM': 'System',
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  bool get _isCurrentMonth => _year == _now.year && _month == _now.month;

  Future<void> _load() async {
    final seq = ++_seq;
    setState(() {
      _busy = true;
      _summary = null;
      _ledger = null;
    });
    final mm = _month.toString().padLeft(2, '0');
    final last = DateTime(_year, _month + 1, 0).day.toString().padLeft(2, '0');
    final api = SelfServiceApi();
    Map<String, dynamic>? summary;
    List<Map<String, dynamic>>? ledger;
    await Future.wait([
      api.monthlySummary(widget.employeeId, _month, _year).then<void>((v) {
        summary = v;
      }).catchError((_) {}),
      api
          .attendanceLedger(
              widget.employeeId, '$_year-$mm-01', '$_year-$mm-$last')
          .then<void>((v) {
        ledger = v;
      }).catchError((_) {}),
    ]);
    if (!mounted || seq != _seq) return;
    setState(() {
      _summary = summary;
      _ledger = ledger;
      _busy = false;
    });
  }

  void _prev() {
    setState(() {
      if (_month == 1) {
        _month = 12;
        _year--;
      } else {
        _month--;
      }
    });
    _load();
  }

  void _next() {
    if (_isCurrentMonth) return;
    setState(() {
      if (_month == 12) {
        _month = 1;
        _year++;
      } else {
        _month++;
      }
    });
    _load();
  }

  String _entryStatus(Map<String, dynamic> e) {
    final day = e['day'];
    return e['recorded'] == true && day is Map
        ? _s(day['status'])
        : _s(e['derivedStatus']);
  }

  String _statusLabel(String s) {
    switch (s) {
      case '':
        return '—';
      case 'NO_RECORD':
        return 'Not Marked';
      case 'FUTURE':
        return 'Upcoming';
      case 'WFH':
        return 'Work From Home';
      default:
        return _titleWords(s);
    }
  }

  Color _statusColor(String s) {
    switch (s) {
      case 'PRESENT':
        return AppColors.success;
      case 'ABSENT':
        return AppColors.danger;
      case 'HALF_DAY':
      case 'ON_LEAVE':
      case 'LEAVE':
      case 'PAID_LEAVE':
      case 'UNPAID_LEAVE':
        return AppColors.warning;
      case 'HOLIDAY':
      case 'WFH':
      case 'FIELD_WORK':
        return AppColors.info;
      default:
        return AppColors.textTertiary;
    }
  }

  String _clock(dynamic ist) {
    final s = _s(ist);
    if (s.isEmpty) return '—';
    final m = RegExp(r'T(\d{2}:\d{2})').firstMatch(s);
    return m != null ? m.group(1)! : s;
  }

  String _minutes(dynamic v) {
    final m = _num(v);
    if (m == null || m <= 0) return '—';
    final h = m ~/ 60;
    final r = (m % 60).toInt();
    return h > 0 ? '${h}h${r > 0 ? ' ${r}m' : ''}' : '${r}m';
  }

  String _numText(dynamic v) {
    final n = _num(v);
    return n == null ? '—' : _days(n);
  }

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final monthName = DateFormat('MMMM yyyy').format(DateTime(_year, _month));
    final nav = _panel(
        t,
        [
          Row(children: [
            IconButton(
                onPressed: _busy ? null : _prev,
                icon: const Icon(Icons.chevron_left_rounded),
                tooltip: 'Previous month'),
            Expanded(
                child: Text(monthName,
                    textAlign: TextAlign.center,
                    style: AppTextStyles.headingSmall
                        .copyWith(color: t.textPrimary))),
            IconButton(
                onPressed: _busy || _isCurrentMonth ? null : _next,
                icon: const Icon(Icons.chevron_right_rounded),
                tooltip: 'Next month'),
          ]),
        ],
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4));

    if (_busy) return Column(children: [nav, _spinner()]);

    final ledger = _ledger;
    final visible = (ledger ?? [])
        .where(
            (e) => e['recorded'] == true || _s(e['derivedStatus']) != 'FUTURE')
        .toList();
    final holidays = ledger == null
        ? null
        : ledger.where((e) => _entryStatus(e) == 'HOLIDAY').length;
    final s = _summary;

    if (s == null && visible.isEmpty) {
      return Column(children: [
        nav,
        _panel(t, [
          Text('No attendance data',
              style: AppTextStyles.bodyMedium
                  .copyWith(color: t.textPrimary, fontWeight: FontWeight.w600)),
          _note(t, 'No attendance records found for $monthName.'),
        ]),
      ]);
    }

    Widget stat(String label, dynamic count, Color color) => Container(
          width: 100,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
              color: color.withOpacity(0.1),
              borderRadius: BorderRadius.circular(AppRadius.md)),
          child: Column(children: [
            Text(count == null ? '—' : _numText(count),
                style: AppTextStyles.headingMedium.copyWith(color: color)),
            Text(label,
                textAlign: TextAlign.center,
                style: AppTextStyles.caption.copyWith(color: t.textSec)),
          ]),
        );
    bool positive(dynamic v) => (_num(v) ?? 0) > 0;

    return Column(children: [
      nav,
      if (s != null)
        _panel(t, [
          if (s['totalWorkingDays'] != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _note(t,
                  '${_numText(s['totalWorkingDays'])} working day${_num(s['totalWorkingDays']) == 1 ? '' : 's'} this month'),
            ),
          Wrap(spacing: 8, runSpacing: 8, children: [
            stat('Present', s['presentDays'], AppColors.success),
            stat('Absent', s['absentDays'], AppColors.danger),
            stat('On Leave', s['leavesTaken'], AppColors.warning),
            stat('Holidays', holidays, AppColors.info),
            if (positive(s['halfDays']))
              stat('Half Days', s['halfDays'], AppColors.warning),
            if (positive(s['wfhDays']))
              stat('Work From Home', s['wfhDays'], AppColors.info),
            if (positive(s['fieldWorkDays']))
              stat('Field Work', s['fieldWorkDays'], AppColors.info),
            if (positive(s['lateDays']))
              stat('Late Arrivals', s['lateDays'], AppColors.danger),
          ]),
          const SizedBox(height: 12),
          Divider(color: t.border),
          _field(t, 'Payable days', _numText(s['payableDays'])),
          _field(
              t,
              'Loss of pay',
              Text(_numText(s['lopDays']),
                  style: AppTextStyles.bodySmall.copyWith(
                      color: positive(s['lopDays'])
                          ? AppColors.danger
                          : t.textPrimary,
                      fontWeight: FontWeight.w500))),
          _field(t, 'Paid days (attended)', _numText(s['paidDays'])),
          _field(
              t,
              'Overtime',
              s['overtimeHours'] != null
                  ? '${_numText(s['overtimeHours'])} h'
                  : '—'),
        ]),
      if (visible.isNotEmpty)
        _panel(t, [
          _heading(t, 'Daily Records'),
          for (final e in visible) _ledgerRow(t, e),
        ]),
    ]);
  }

  Widget _ledgerRow(ThemeController t, Map<String, dynamic> e) {
    final day = e['day'] is Map ? Map<String, dynamic>.from(e['day']) : null;
    final status = _entryStatus(e);
    final notes = <MapEntry<String, Color>>[];
    if (day?['isLate'] == true)
      notes.add(const MapEntry('Late', AppColors.warning));
    if (day?['isEarlyCheckout'] == true) {
      notes.add(const MapEntry('Early out', AppColors.warning));
    }
    if (day?['isHalfDay'] == true && status != 'HALF_DAY') {
      notes.add(const MapEntry('Half day', AppColors.warning));
    }
    final src = _sourceLabels[_s(day?['source'])];
    if (src != null) notes.add(MapEntry(src, AppColors.textTertiary));
    if (_orNull(day?['regularisedAt']) != null) {
      notes.add(const MapEntry('Regularised', AppColors.textTertiary));
    }
    final anomalies =
        e['anomalies'] is List ? (e['anomalies'] as List).length : 0;
    if (anomalies > 0) {
      notes.add(MapEntry('$anomalies anomal${anomalies == 1 ? 'y' : 'ies'}',
          AppColors.danger));
    }
    final date = DateTime.tryParse(_s(e['date']));
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
          color: t.surfaceVar,
          borderRadius: BorderRadius.circular(AppRadius.md)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          width: 52,
          child: Column(children: [
            Text(
                date == null
                    ? _s(e['date'])
                    : DateFormat('dd MMM').format(date),
                style: AppTextStyles.bodySmall.copyWith(
                    color: t.textPrimary, fontWeight: FontWeight.w600)),
            if (date != null)
              Text(DateFormat('EEE').format(date),
                  style: AppTextStyles.caption.copyWith(color: t.textTert)),
          ]),
        ),
        const SizedBox(width: 8),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(
                  child: _pill(_statusLabel(status), _statusColor(status))),
            ]),
            const SizedBox(height: 4),
            Text(
                'In ${_clock(day?['punchInTimeIST'])}  ·  Out ${_clock(day?['punchOutTimeIST'])}  ·  ${_minutes(day?['workingMinutes'])}',
                style: AppTextStyles.caption.copyWith(color: t.textSec)),
            if (notes.isNotEmpty) ...[
              const SizedBox(height: 4),
              Wrap(spacing: 4, runSpacing: 4, children: [
                for (final n in notes) _pill(n.key, n.value),
              ]),
            ],
            if (_orNull(day?['remarks']) != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(_s(day?['remarks']),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.caption.copyWith(color: t.textTert)),
              ),
          ]),
        ),
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// ACTIVE SESSIONS — ActiveSessionsPage.jsx
// ═══════════════════════════════════════════════════════════════════════════════
String _friendlyDevice(dynamic uaRaw) {
  final ua = _s(uaRaw);
  if (ua.isEmpty) return 'Unknown device';
  // the phone app's own requests (Dio) say "Dart/…"
  if (RegExp(r'Dart/').hasMatch(ua)) return 'HRMS mobile app';
  final browser = RegExp(r'Edg/').hasMatch(ua)
      ? 'Edge'
      : RegExp(r'Chrome/').hasMatch(ua)
          ? 'Chrome'
          : RegExp(r'Firefox/').hasMatch(ua)
              ? 'Firefox'
              : RegExp(r'Safari/').hasMatch(ua)
                  ? 'Safari'
                  : 'Browser';
  final os = RegExp(r'Windows NT 10').hasMatch(ua)
      ? 'Windows 10/11'
      : RegExp(r'Mac OS X').hasMatch(ua)
          ? 'macOS'
          : RegExp(r'Android').hasMatch(ua)
              ? 'Android'
              : RegExp(r'iPhone|iPad').hasMatch(ua)
                  ? 'iOS'
                  : RegExp(r'Linux').hasMatch(ua)
                      ? 'Linux'
                      : 'Unknown OS';
  return '$browser on $os';
}

class ActiveSessionsPage extends StatefulWidget {
  const ActiveSessionsPage({super.key});

  @override
  State<ActiveSessionsPage> createState() => _ActiveSessionsPageState();
}

class _ActiveSessionsPageState extends State<ActiveSessionsPage> {
  List<Map<String, dynamic>> _sessions = [];
  bool _busy = true;
  String? _revoking;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _busy = true);
    try {
      final list = await SelfServiceApi().listSessions();
      if (mounted) setState(() => _sessions = list);
    } catch (_) {
      _snack('Active sessions', 'Failed to load active sessions.', ok: false);
      if (mounted) setState(() => _sessions = []);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _revoke(Map<String, dynamic> s) async {
    final current = s['isCurrent'] == true;
    final ok = await _confirm(
      current ? 'Sign Out This Device' : 'Sign Out Session',
      current
          ? 'You are about to sign out the current device. You will be returned to the login screen.'
          : 'Sign out the session on ${_friendlyDevice(s['deviceInfo'])}? The user on that device will need to log in again.',
      yes: 'Sign Out',
      danger: true,
    );
    if (!ok) return;
    final id = _s(s['sessionId']);
    setState(() => _revoking = id);
    try {
      await SelfServiceApi().deleteSession(id);
      _snack('Signed out', 'Session revoked.');
      if (current) {
        Get.find<AuthController>().logout();
        return;
      }
      await _load();
    } catch (_) {
      _snack('Active sessions', 'Failed to revoke session.', ok: false);
    } finally {
      if (mounted) setState(() => _revoking = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    return Scaffold(
      backgroundColor: t.bg,
      appBar: _backBar(context, t, 'Active Sessions'),
      body: _busy
          ? _spinner()
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                children: [
                  _note(
                      t,
                      "Devices and browsers currently signed in to your account. "
                      "Sign out any device you don't recognise."),
                  const SizedBox(height: 14),
                  if (_sessions.isEmpty)
                    _panel(t, [
                      Text('No active sessions',
                          style: AppTextStyles.bodyMedium.copyWith(
                              color: t.textPrimary,
                              fontWeight: FontWeight.w600)),
                      _note(t,
                          'You have no other active sessions besides the current one.'),
                    ])
                  else
                    for (final s in _sessions)
                      _panel(t, [
                        Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(_friendlyDevice(s['deviceInfo']),
                                  style: AppTextStyles.bodyMedium.copyWith(
                                      color: t.textPrimary,
                                      fontWeight: FontWeight.w600)),
                              if (s['isCurrent'] == true)
                                _pill('This device', AppColors.success),
                            ]),
                        const SizedBox(height: 8),
                        _field(t, 'IP Address', _orNull(s['ipAddress']) ?? '—'),
                        _field(
                            t,
                            'Session Started',
                            _orNull(s['createdAt']) == null
                                ? '—'
                                : _date(
                                    s['createdAt'], 'dd MMM yyyy, hh:mm a')),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed:
                                _revoking != null ? null : () => _revoke(s),
                            style: TextButton.styleFrom(
                                foregroundColor: AppColors.danger),
                            child: _revoking == _s(s['sessionId'])
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2))
                                : Text(s['isCurrent'] == true
                                    ? 'Sign Out This Device'
                                    : 'Sign Out'),
                          ),
                        ),
                      ]),
                ],
              ),
            ),
    );
  }
}

// ── shared bits ───────────────────────────────────────────────────────────────
Widget _spinner() => const Padding(
      padding: EdgeInsets.all(24),
      child: Center(
          child: SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2))),
    );

/// The app's top bar with a back button (as on My Profile).
PreferredSizeWidget _backBar(
        BuildContext context, ThemeController t, String title) =>
    SharedAppBar(
      title: title,
      showMenuButton: false,
      leading: Padding(
        padding: const EdgeInsets.all(10),
        child: GestureDetector(
          onTap: () => Navigator.of(context).maybePop(),
          child: Container(
            decoration: BoxDecoration(
              color: t.surfaceVar,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: t.border),
            ),
            child: Icon(Icons.arrow_back_rounded, color: t.textSec, size: 20),
          ),
        ),
      ),
    );
