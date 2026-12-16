import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';

import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/shared_widgets.dart';
import '../../data/employee_api.dart';
import 'employee_edit_page.dart';

// ═══════════════════════════════════════════════════════════════════════════════
// APPROVALS → HISTORY — the portal's /approvals/history, read-only
//
// Portal sources: pages/approval/HistoryPage.jsx + components/MyRequestsList.jsx
//
// The caller's OWN submitted requests with their approval status. A supervisor,
// who cannot approve anything, sees only this — so there are NO approve / reject
// actions anywhere on this page.
//
// Two feeds, fetched independently (one service down never blanks the page):
//   GET /api/v1/employees/my-submissions   (core)    — onboarding hires
//   GET /api/v1/approvals/my-history       (payroll) — leave today, more later
// Each row is normalised to { type, referenceId, subject, status, myRole,
// submittedOn, reason }, merged, and sorted newest first.
//
// Opening a row: only an ONBOARDING row's referenceId IS an employee id, so only
// it opens — on the portal the employee's Details page, here the employee's
// edit page. Needs employee.read (the Details route's own permission). A payroll
// row's referenceId is the request's own id, so it opens nothing rather than
// the wrong employee.
// ═══════════════════════════════════════════════════════════════════════════════

/// One History row — the portal's normalised shape.
class HistoryRow {
  final String type; // ONBOARDING | LEAVE | ATTENDANCE | EXPENSE | …
  final int? referenceId;
  final String subject;
  final String
      status; // PENDING | APPROVED | REJECTED (payroll may send others)
  final String? myRole;
  final String? submittedOn; // as the server sent it
  final String? reason; // the approver's message — shown on REJECTED rows

  const HistoryRow({
    required this.type,
    required this.referenceId,
    required this.subject,
    required this.status,
    this.myRole,
    this.submittedOn,
    this.reason,
  });

  static int? _int(dynamic v) =>
      v is int ? v : int.tryParse(v?.toString() ?? '');

  /// Core onboarding statuses → the normalised vocabulary.
  static String _normaliseCoreStatus(dynamic s) => s == 'PENDING_APPROVAL'
      ? 'PENDING'
      : s == 'REJECTED'
          ? 'REJECTED'
          : 'APPROVED';

  /// A row of GET /employees/my-submissions.
  factory HistoryRow.fromSubmission(Map<String, dynamic> r) {
    final id = _int(r['employeeId']);
    final name = (r['fullName'] ?? '').toString();
    return HistoryRow(
      type: 'ONBOARDING',
      referenceId: id,
      subject: name.isNotEmpty ? name : '#${id ?? ''}',
      status: _normaliseCoreStatus(r['status']),
      myRole: r['myRole']?.toString(),
      submittedOn: r['submittedOn']?.toString(),
      reason: r['rejectionReason']?.toString(),
    );
  }

  /// A row of GET /approvals/my-history (payroll flows).
  factory HistoryRow.fromPayroll(Map<String, dynamic> r) => HistoryRow(
        type: (r['type'] ?? '').toString(),
        referenceId: _int(r['referenceId']),
        subject: (r['subject'] ?? '').toString(),
        status: (r['status'] ?? '').toString(),
        myRole: r['myRole']?.toString(),
        submittedOn: r['submittedOn']?.toString(),
        reason: r['reason']?.toString(), // payroll flows send none yet
      );

  /// The employee a row is about, or null — only an onboarding row's
  /// referenceId is an employee id (employeeIdOfHistoryRow).
  int? get employeeId => type == 'ONBOARDING' ? referenceId : null;

  /// The submitted-on date as the portal filters it: the first 10 characters
  /// of what the server sent (YYYY-MM-DD).
  String? get submittedDay {
    final s = submittedOn;
    if (s == null || s.isEmpty) return null;
    return s.length >= 10 ? s.substring(0, 10) : s;
  }
}

const Map<String, String> historyTypeLabels = {
  'ONBOARDING': 'Onboarding',
  'LEAVE': 'Leave',
  'ATTENDANCE': 'Attendance',
  'EXPENSE': 'Expense',
};

/// The portal's formatDate: the instant shown in IST as "dd MMM yyyy".
/// A date-only value ("2026-04-01") is shown as that date.
String formatHistoryDate(String? v) {
  if (v == null || v.isEmpty) return '—';
  final d = DateTime.tryParse(v);
  if (d == null) return v;
  final dateOnly = v.length == 10;
  final shown =
      dateOnly ? d : d.toUtc().add(const Duration(hours: 5, minutes: 30));
  return DateFormat('dd MMM yyyy').format(shown);
}

// ═══════════════════════════════════════════════════════════════════════════════
// CONTROLLER — the fetch, the merge and the filters (MyRequestsList)
// ═══════════════════════════════════════════════════════════════════════════════
class ApprovalHistoryController extends GetxController {
  final Dio _dio = ApiClient.instance;
  final EmployeeApi _api = EmployeeApi();

  final rows = <HistoryRow>[].obs;
  final loading = false.obs;

  // Filters — the portal's four: Status, Type, From, To.
  final statusFilter = 'ALL'.obs;
  final typeFilter = 'ALL'.obs;
  final fromDate = RxnString(); // YYYY-MM-DD
  final toDate = RxnString();

  /// employee.read — the Details route's own permission. Without it a row
  /// cannot be opened (on the portal the link would end at the route guard).
  final canOpenEmployee = false.obs;

  static const statusOptions = <String, String>{
    'ALL': 'All statuses',
    'PENDING': 'Pending',
    'APPROVED': 'Approved',
    'REJECTED': 'Rejected',
  };

  static const typeOptions = <String, String>{
    'ALL': 'All types',
    'ONBOARDING': 'Onboarding',
    'LEAVE': 'Leave',
    'ATTENDANCE': 'Attendance',
    'EXPENSE': 'Expense',
  };

  int _loadSeq = 0;

  @override
  void onInit() {
    super.onInit();
    load();
  }

  /// Still pending — the portal's badge count.
  int get pendingCount => rows.where((r) => r.status == 'PENDING').length;

  bool get filtersDirty =>
      statusFilter.value != 'ALL' ||
      typeFilter.value != 'ALL' ||
      (fromDate.value ?? '').isNotEmpty ||
      (toDate.value ?? '').isNotEmpty;

  void clearAll() {
    statusFilter.value = 'ALL';
    typeFilter.value = 'ALL';
    fromDate.value = null;
    toDate.value = null;
  }

  List<HistoryRow> get visibleRows => rows.where((r) {
        final statusOk =
            statusFilter.value == 'ALL' || r.status == statusFilter.value;
        final typeOk = typeFilter.value == 'ALL' || r.type == typeFilter.value;
        final d = r.submittedDay;
        final from = fromDate.value ?? '';
        final to = toDate.value ?? '';
        final fromOk = from.isEmpty || (d != null && d.compareTo(from) >= 0);
        final toOk = to.isEmpty || (d != null && d.compareTo(to) <= 0);
        return statusOk && typeOk && fromOk && toOk;
      }).toList();

  /// A row opens only when it is about an employee AND the caller may read
  /// employees.
  bool canOpen(HistoryRow r) => canOpenEmployee.value && r.employeeId != null;

  static List<dynamic> _toArray(dynamic body) {
    final data = body is Map ? body['data'] : null;
    if (data is List) return data;
    if (data is Map && data['content'] is List) return data['content'] as List;
    return const [];
  }

  Future<List<HistoryRow>> _core() async {
    try {
      final res = await _dio.get('/api/v1/employees/my-submissions');
      return _toArray(res.data)
          .whereType<Map>()
          .map((e) => HistoryRow.fromSubmission(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<List<HistoryRow>> _payroll() async {
    try {
      final res = await _dio.get('/api/v1/approvals/my-history');
      return _toArray(res.data)
          .whereType<Map>()
          .map((e) => HistoryRow.fromPayroll(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> _loadPermission() async {
    try {
      final data = await _api.getBootstrap();
      final list = (data['permissions'] as List?) ?? const [];
      canOpenEmployee.value =
          list.map((e) => e.toString()).contains('employee.read');
    } catch (_) {
      canOpenEmployee.value = false;
    }
  }

  Future<void> load() async {
    final seq = ++_loadSeq;
    loading.value = true;
    try {
      // Both feeds independently, plus the permission — one failing never
      // blanks the others (Promise.allSettled).
      final results = await Future.wait([_core(), _payroll()]);
      await _loadPermission();
      if (seq != _loadSeq) return;
      final merged = [...results[0], ...results[1]]
        ..sort((a, b) => (b.submittedOn ?? '').compareTo(a.submittedOn ?? ''));
      rows.assignAll(merged);
    } catch (_) {
      if (seq == _loadSeq) rows.clear();
    } finally {
      if (seq == _loadSeq) loading.value = false;
    }
  }

  /// Open the employee — the app's employee edit page. History refreshes on the
  /// way back, so a change made there shows here.
  Future<void> open(HistoryRow r) async {
    final id = canOpen(r) ? r.employeeId : null;
    if (id == null) return;
    await Get.to(() => EmployeeEditPage(employeeId: id),
        transition: Transition.cupertino);
    await load();
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// PAGE — "History" (Approvals › History)
// ═══════════════════════════════════════════════════════════════════════════════
class ApprovalHistoryPage extends StatelessWidget {
  const ApprovalHistoryPage({super.key});

  @override
  Widget build(BuildContext context) {
    final ctrl = Get.put(ApprovalHistoryController(), tag: 'approvalHistory');
    return Obx(() {
      final t = ThemeController.to;
      return Scaffold(
        backgroundColor: t.bg,
        appBar: SharedAppBar(
          title: 'History',
          subtitle: 'Approvals › History',
          extraActions: [
            IconButton(
              icon: Icon(Icons.refresh_rounded, color: t.textSec, size: 20),
              onPressed: ctrl.load,
            ),
          ],
        ),
        body: RefreshIndicator(
          onRefresh: ctrl.load,
          color: AppColors.accent,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            children: [
              _HistoryFilters(ctrl: ctrl, t: t),
              const SizedBox(height: 16),
              _HistoryTable(ctrl: ctrl, t: t),
              const SizedBox(height: 24),
            ],
          ),
        ),
      );
    });
  }
}

// ── Filter bar: Status · Type · From · To · Clear ───────────────────────────────
class _HistoryFilters extends StatelessWidget {
  final ApprovalHistoryController ctrl;
  final ThemeController t;
  const _HistoryFilters({required this.ctrl, required this.t});

  InputDecoration _deco(String label) => InputDecoration(
        labelText: label,
        labelStyle: AppTextStyles.caption.copyWith(color: t.textSec),
        isDense: true,
        filled: true,
        fillColor: t.surfaceVar,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: BorderSide(color: t.border)),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: BorderSide(color: t.border)),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: const BorderSide(color: AppColors.accent, width: 1.5)),
      );

  Widget _select(String label, Map<String, String> options, RxString value) {
    return DropdownButtonFormField<String>(
      // Keyed by the value, so "Clear" resets the field it shows.
      key: ValueKey('$label-${value.value}'),
      value: value.value,
      isExpanded: true,
      decoration: _deco(label),
      dropdownColor: t.surface,
      style: AppTextStyles.bodySmall.copyWith(color: t.textPrimary),
      items: options.entries
          .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
          .toList(),
      onChanged: (v) => value.value = v ?? 'ALL',
    );
  }

  Widget _date(BuildContext context, String label, RxnString value) {
    final v = value.value;
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.md),
      onTap: () async {
        final initial = DateTime.tryParse(v ?? '') ?? DateTime.now();
        final picked = await showDatePicker(
          context: context,
          initialDate: initial,
          firstDate: DateTime(2000),
          lastDate: DateTime(2100),
        );
        if (picked != null) {
          value.value = DateFormat('yyyy-MM-dd').format(picked);
        }
      },
      child: InputDecorator(
        decoration: _deco(label).copyWith(
          suffixIcon: v == null
              ? Icon(Icons.calendar_today_rounded, size: 16, color: t.textTert)
              : IconButton(
                  icon: Icon(Icons.close_rounded, size: 16, color: t.textTert),
                  onPressed: () => value.value = null,
                ),
        ),
        child: Text(
            v == null
                ? 'dd/mm/yyyy'
                : DateFormat('dd/MM/yyyy').format(DateTime.parse(v)),
            style: AppTextStyles.bodySmall
                .copyWith(color: v == null ? t.textTert : t.textPrimary)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() => Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: t.surface,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: t.border),
          ),
          child: Column(children: [
            Row(children: [
              Expanded(
                  child: _select(
                      'Status',
                      ApprovalHistoryController.statusOptions,
                      ctrl.statusFilter)),
              const SizedBox(width: 10),
              Expanded(
                  child: _select('Type', ApprovalHistoryController.typeOptions,
                      ctrl.typeFilter)),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: _date(context, 'From', ctrl.fromDate)),
              const SizedBox(width: 10),
              Expanded(child: _date(context, 'To', ctrl.toDate)),
            ]),
            if (ctrl.filtersDirty)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: ctrl.clearAll,
                  child: const Text('Clear'),
                ),
              ),
          ]),
        ));
  }
}

// ── The table: Subject · Type · Status · Submitted · Reason ────────────────────
class _HistoryTable extends StatelessWidget {
  final ApprovalHistoryController ctrl;
  final ThemeController t;
  const _HistoryTable({required this.ctrl, required this.t});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      if (ctrl.loading.value) {
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 48),
          child: Center(child: CircularProgressIndicator()),
        );
      }
      final rows = ctrl.visibleRows;
      if (rows.isEmpty) {
        return Container(
          padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 16),
          decoration: BoxDecoration(
            color: t.surface,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: t.border),
          ),
          child: Text('No requests match these filters.',
              textAlign: TextAlign.center,
              style: AppTextStyles.bodySmall.copyWith(color: t.textSec)),
        );
      }
      return Column(children: [
        for (final r in rows) ...[
          _HistoryRowCard(row: r, ctrl: ctrl, t: t),
          const SizedBox(height: 10),
        ],
      ]);
    });
  }
}

class _HistoryRowCard extends StatelessWidget {
  final HistoryRow row;
  final ApprovalHistoryController ctrl;
  final ThemeController t;
  const _HistoryRowCard(
      {required this.row, required this.ctrl, required this.t});

  @override
  Widget build(BuildContext context) {
    final openable = ctrl.canOpen(row);
    final rejectedWithReason =
        row.status == 'REJECTED' && (row.reason ?? '').isNotEmpty;
    final subject = row.subject.isNotEmpty
        ? row.subject
        : (row.employeeId != null ? '#${row.employeeId}' : '—');

    return Material(
      color: t.surface,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        // Only a row that is about an employee opens — the rest stay inert.
        onTap: openable ? () => ctrl.open(row) : null,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: t.border),
          ),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            // Subject — a link when it opens the employee
            Row(children: [
              Expanded(
                child: Text(subject,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.bodyMedium.copyWith(
                      fontWeight: FontWeight.w600,
                      color: openable ? AppColors.accent : t.textPrimary,
                      decoration: openable ? TextDecoration.underline : null,
                      decorationColor: AppColors.accent,
                    )),
              ),
              const SizedBox(width: 8),
              HistoryStatusBadge(status: row.status),
              if (openable) ...[
                const SizedBox(width: 4),
                Icon(Icons.chevron_right_rounded, size: 20, color: t.textTert),
              ],
            ]),
            const SizedBox(height: 10),
            Row(children: [
              _cell('TYPE', historyTypeLabels[row.type] ?? row.type),
              _cell('SUBMITTED', formatHistoryDate(row.submittedOn)),
            ]),
            const SizedBox(height: 8),
            Text('REASON',
                style: AppTextStyles.caption.copyWith(
                    fontSize: 9,
                    color: t.textTert,
                    letterSpacing: 0.5,
                    fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            // The approver's message on a REJECTED row — truncated, the full
            // text on tap (the portal shows it on hover).
            rejectedWithReason
                ? Tooltip(
                    message: row.reason!,
                    triggerMode: TooltipTriggerMode.tap,
                    showDuration: const Duration(seconds: 6),
                    child: Text(row.reason!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.bodySmall
                            .copyWith(fontSize: 12, color: AppColors.danger)),
                  )
                : Text('—',
                    style: AppTextStyles.bodySmall
                        .copyWith(fontSize: 12, color: t.textPrimary)),
          ]),
        ),
      ),
    );
  }

  Widget _cell(String label, String value) => Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label,
              style: AppTextStyles.caption.copyWith(
                  fontSize: 9,
                  color: t.textTert,
                  letterSpacing: 0.5,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          Text(value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.bodySmall
                  .copyWith(fontSize: 12, color: t.textPrimary)),
        ]),
      );
}

/// The portal's StatusBadge for the History vocabulary: Pending = warning,
/// Approved = success, Rejected = danger; anything else is shown in words.
class HistoryStatusBadge extends StatelessWidget {
  final String status;
  const HistoryStatusBadge({super.key, required this.status});

  @override
  Widget build(BuildContext context) {
    final (Color bg, Color fg) = switch (status.toUpperCase()) {
      'APPROVED' => (AppColors.successLight, AppColors.success),
      'PENDING' || 'PENDING_APPROVAL' => (
          AppColors.warningLight,
          AppColors.warning
        ),
      'REJECTED' => (AppColors.dangerLight, AppColors.danger),
      _ => (const Color(0xFFE2E8F0), AppColors.textSecondary),
    };
    final words = status.isEmpty
        ? '—'
        : status
            .toLowerCase()
            .split('_')
            .where((w) => w.isNotEmpty)
            .toList()
            .asMap()
            .entries
            .map((e) => e.key == 0
                ? '${e.value[0].toUpperCase()}${e.value.substring(1)}'
                : e.value)
            .join(' ');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
          color: bg, borderRadius: BorderRadius.circular(AppRadius.full)),
      child: Text(words,
          style: AppTextStyles.caption
              .copyWith(color: fg, fontWeight: FontWeight.w600, fontSize: 11)),
    );
  }
}
