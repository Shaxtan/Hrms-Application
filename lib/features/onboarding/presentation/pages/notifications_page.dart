import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/shared_widgets.dart';
import '../../data/self_service_api.dart';
import 'employee_edit_page.dart';
import 'profile_page.dart';

// ═══════════════════════════════════════════════════════════════════════════════
// NOTIFICATIONS — the portal's components/layout/NotificationBell.jsx,
// store/slices/notificationSlice.js, constants/notificationTypes.js and
// pages/notification/NotificationsPage.jsx.
//
//   GET   /api/v1/notifications/unread-count   — the bell's red count
//   POST  /api/v1/notifications/list           — {page, size, filters}
//   PATCH /api/v1/notifications/{id}/read      — opening one marks it read
//   PATCH /api/v1/notifications/read-all       — "Mark all as read"
//
// The bell asks for the count every 60 seconds while the app is open and in
// front (and when it comes back to the front), and again whenever it is
// opened. Opening it shows your latest 10, "Mark all as read" and "See all".
// ═══════════════════════════════════════════════════════════════════════════════

// ── notificationTypes.js ──────────────────────────────────────────────────────
class _NType {
  final String label;
  final String tone; // warning · success · danger · info · primary
  const _NType(this.label, this.tone);
}

const Map<String, _NType> kNotificationTypes = {
  'LEAVE_REQUEST_SUBMITTED': _NType('Leave request to approve', 'warning'),
  'REGULARISATION_SUBMITTED':
      _NType('Attendance correction to approve', 'warning'),
  'IT_DECLARATION_SUBMITTED': _NType('IT declaration to review', 'warning'),
  'EXPENSE_CLAIM_SUBMITTED': _NType('Expense claim to approve', 'warning'),
  'DEPLOYMENT_SUBMITTED': _NType('Deployment change to approve', 'warning'),
  'ONBOARDING_SUBMITTED': _NType('New employee to approve', 'warning'),
  'PAYROLL_RUN_READY': _NType('Payroll ready for approval', 'warning'),
  'PAYMENT_BATCH_READY': _NType('Salary payment to authorise', 'warning'),
  'FNF_READY': _NType('Full and final to approve', 'warning'),
  'BONUS_RUN_READY': _NType('Bonus to approve', 'warning'),
  'LEAVE_APPROVED': _NType('Leave approved', 'success'),
  'LEAVE_REJECTED': _NType('Leave not approved', 'danger'),
  'LEAVE_CANCELLED': _NType('Leave cancelled', 'info'),
  'REGULARISATION_APPROVED':
      _NType('Attendance correction approved', 'success'),
  'REGULARISATION_REJECTED':
      _NType('Attendance correction not approved', 'danger'),
  'IT_DECLARATION_APPROVED': _NType('IT declaration approved', 'success'),
  'IT_DECLARATION_REJECTED': _NType('IT declaration returned', 'danger'),
  'EXPENSE_CLAIM_APPROVED': _NType('Expense claim approved', 'success'),
  'EXPENSE_CLAIM_REJECTED': _NType('Expense claim not approved', 'danger'),
  'DEPLOYMENT_APPROVED': _NType('Deployment change approved', 'success'),
  'DEPLOYMENT_REJECTED': _NType('Deployment change not approved', 'danger'),
  'ONBOARDING_APPROVED': _NType('New employee approved', 'success'),
  'ONBOARDING_REJECTED': _NType('New employee not approved', 'danger'),
  'PAYROLL_RUN_APPROVED': _NType('Payroll approved', 'success'),
  'PAYROLL_RUN_REJECTED': _NType('Payroll sent back', 'danger'),
  'PAYROLL_RUN_FAILED': _NType('Payroll run failed', 'danger'),
  'PAYMENT_BATCH_AUTHORISED': _NType('Salary payment authorised', 'success'),
  'FNF_APPROVED': _NType('Full and final approved', 'success'),
  'BONUS_RUN_APPROVED': _NType('Bonus approved', 'success'),
  'PAYSLIP_READY': _NType('Your payslip is ready', 'primary'),
  'DOCUMENT_EXPIRING': _NType('Document expiring soon', 'warning'),
};

String notificationTypeLabel(String? type) {
  if (type == null || type.isEmpty) return 'Notification';
  final known = kNotificationTypes[type];
  if (known != null) return known.label;
  final words = type.replaceAll('_', ' ').toLowerCase();
  return words[0].toUpperCase() + words.substring(1);
}

String _typeOf(Map<String, dynamic> n) =>
    (n['notificationType'] ?? n['type'] ?? '').toString();

/// subject, else title, else the type's words.
String notificationTitle(Map<String, dynamic> n) {
  for (final k in ['subject', 'title']) {
    final v = n[k]?.toString().trim() ?? '';
    if (v.isNotEmpty) return v;
  }
  return notificationTypeLabel(_typeOf(n));
}

String? _body(Map<String, dynamic> n) {
  final v = (n['bodyText'] ?? n['body'])?.toString().trim() ?? '';
  return v.isEmpty ? null : v;
}

bool _isRead(Map<String, dynamic> n) => n['isRead'] == true;

Color _toneColor(String type) {
  switch (kNotificationTypes[type]?.tone ?? 'info') {
    case 'warning':
      return AppColors.warning;
    case 'success':
      return AppColors.success;
    case 'danger':
      return AppColors.danger;
    case 'primary':
      return AppColors.accent;
    default:
      return AppColors.info;
  }
}

DateTime? _when(Map<String, dynamic> n) =>
    DateTime.tryParse(n['createdAt']?.toString() ?? '')?.toLocal();

/// "just now", "5 min ago", "3 h ago", "2 days ago", then the date
/// (the portal's formatTimeAgo).
String _timeAgo(DateTime d) {
  final s = DateTime.now().difference(d).inSeconds;
  if (s < 60) return 'just now';
  final m = s ~/ 60;
  if (m < 60) return '$m min ago';
  final h = m ~/ 60;
  if (h < 24) return '$h h ago';
  final days = h ~/ 24;
  if (days < 7) return days == 1 ? '1 day ago' : '$days days ago';
  return DateFormat('dd MMM yyyy').format(d);
}

/// The portal's notificationLink: a deepLink that is an in-app path. On the
/// phone the screens that exist here open; any other link only marks it read.
void openNotificationLink(Map<String, dynamic> n) {
  final link = n['deepLink'];
  if (link is! String || !link.startsWith('/') || link.startsWith('//')) {
    return;
  }
  final path = link.split('?').first;
  void toTab(int i) {
    Get.until((r) => r.isFirst || r.settings.name == '/home');
    TabSwitcher.switchTo(i);
  }

  if (path.startsWith('/approvals')) {
    toTab(3);
  } else if (path.startsWith('/attendance')) {
    toTab(4);
  } else if (path == '/profile' || path.startsWith('/profile/')) {
    Get.to(() => const ProfilePage(), transition: Transition.cupertino);
  } else {
    final m = RegExp(r'^/employees/(\d+)').firstMatch(path);
    if (m != null) {
      Get.to(() => EmployeeEditPage(employeeId: int.parse(m.group(1)!)),
          transition: Transition.cupertino);
    } else if (path.startsWith('/employees')) {
      toTab(1);
    } else if (path == '/dashboard' || path == '/') {
      toTab(0);
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// CONTROLLER — the notification slice: unreadCount, the page's list
// ═══════════════════════════════════════════════════════════════════════════════
class NotificationController extends GetxController
    with WidgetsBindingObserver {
  static NotificationController get to =>
      Get.isRegistered<NotificationController>()
          ? Get.find<NotificationController>()
          : Get.put(NotificationController(), permanent: true);

  final _api = SelfServiceApi();
  static const pollEvery = Duration(seconds: 60);
  static const pageSize = 20;

  final unreadCount = 0.obs;

  // ── the bell's latest 10 ──
  final latest = <Map<String, dynamic>>[].obs;
  final latestLoading = false.obs;
  final latestFailed = false.obs;

  // ── the page ──
  final list = <Map<String, dynamic>>[].obs;
  final loading = false.obs;
  final page = 0.obs;
  final total = 0.obs;
  final totalPages = 0.obs;
  final filter = 'all'.obs; // all · unread
  final type = ''.obs;
  final dateFrom = ''.obs; // yyyy-MM-dd
  final markingAll = false.obs;
  int _seq = 0;

  Timer? _timer;
  int _users = 0;
  bool _inFront = true;

  /// The bell calls this when it appears; polling runs while one is shown.
  void attach() {
    _users++;
    if (_users == 1) {
      latest.clear(); // nothing of an earlier sign-in shows in the panel
      WidgetsBinding.instance.addObserver(this);
      fetchUnreadCount();
      _timer?.cancel();
      _timer = Timer.periodic(pollEvery, (_) {
        if (_inFront) fetchUnreadCount();
      });
    }
  }

  void detach() {
    if (_users > 0) _users--;
    if (_users == 0) {
      _timer?.cancel();
      _timer = null;
      WidgetsBinding.instance.removeObserver(this);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _inFront = state == AppLifecycleState.resumed;
    if (_inFront) fetchUnreadCount(); // the portal's focus / visibilitychange
  }

  @override
  void onClose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.onClose();
  }

  /// A new sign-in starts from nothing (the controller outlives a logout).
  void resetForNewSession() {
    unreadCount.value = 0;
    latest.clear();
    list.clear();
    page.value = 0;
    total.value = 0;
    totalPages.value = 0;
    filter.value = 'all';
    type.value = '';
    dateFrom.value = '';
  }

  Future<void> fetchUnreadCount() async {
    try {
      unreadCount.value = await _api.unreadCount();
    } catch (_) {
      // the count is best-effort — the bell keeps its last number
    }
  }

  Future<void> loadLatest() async {
    latestLoading.value = true;
    try {
      final res = await _api.listNotifications(page: 0, size: 10);
      latest.assignAll(res.rows);
      latestFailed.value = false;
    } catch (_) {
      latestFailed.value = true;
    } finally {
      latestLoading.value = false;
    }
  }

  Future<void> loadPage() async {
    final seq = ++_seq;
    final filters = <String, dynamic>{};
    if (filter.value == 'unread') filters['isRead'] = false;
    if (type.value.isNotEmpty) filters['notificationType'] = type.value;
    if (dateFrom.value.isNotEmpty) filters['dateFrom'] = dateFrom.value;
    loading.value = true;
    try {
      final res = await _api.listNotifications(
          page: page.value, size: pageSize, filters: filters);
      if (seq != _seq) return;
      list.assignAll(res.rows);
      total.value = res.totalRecords;
      totalPages.value = res.totalPages;
    } catch (e) {
      if (seq != _seq) return;
      list.clear();
      Get.snackbar('Notifications',
          SelfServiceApi.errorMessage(e) ?? 'Failed to load notifications',
          backgroundColor: AppColors.danger,
          colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM);
    } finally {
      if (seq == _seq) loading.value = false;
    }
  }

  void setFilter(String f) {
    filter.value = f;
    page.value = 0;
    loadPage();
  }

  void setType(String t) {
    type.value = t;
    page.value = 0;
    loadPage();
  }

  void setDateFrom(String d) {
    dateFrom.value = d;
    page.value = 0;
    loadPage();
  }

  void resetFilters() {
    filter.value = 'all';
    type.value = '';
    dateFrom.value = '';
    page.value = 0;
    loadPage();
  }

  void goToPage(int p) {
    page.value = p;
    loadPage();
  }

  void _markLocally(dynamic id) {
    for (final l in [latest, list]) {
      final i = l.indexWhere((n) => n['id'] == id);
      if (i >= 0) l[i] = {...l[i], 'isRead': true};
    }
  }

  /// Opening one: it is marked read (once) and its link opens.
  Future<void> open(Map<String, dynamic> n) async {
    if (!_isRead(n)) {
      try {
        await _api.markRead(n['id']);
        _markLocally(n['id']);
        if (unreadCount.value > 0) unreadCount.value--;
      } catch (_) {}
      fetchUnreadCount();
    }
    openNotificationLink(n);
  }

  Future<void> markAll({bool reloadPage = false}) async {
    markingAll.value = true;
    try {
      await _api.markAllRead();
      latest.assignAll(latest.map((n) => {...n, 'isRead': true}).toList());
      list.assignAll(list.map((n) => {...n, 'isRead': true}).toList());
      unreadCount.value = 0;
      if (reloadPage) await loadPage();
    } catch (e) {
      Get.snackbar('Notifications',
          SelfServiceApi.errorMessage(e) ?? 'Failed to mark all read',
          backgroundColor: AppColors.danger,
          colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM);
    } finally {
      markingAll.value = false;
      fetchUnreadCount();
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// THE BELL — goes in an app bar's actions
// ═══════════════════════════════════════════════════════════════════════════════
class NotificationBell extends StatefulWidget {
  const NotificationBell({super.key});
  @override
  State<NotificationBell> createState() => _NotificationBellState();
}

class _NotificationBellState extends State<NotificationBell> {
  late final NotificationController c;

  @override
  void initState() {
    super.initState();
    c = NotificationController.to;
    c.attach();
  }

  @override
  void dispose() {
    c.detach();
    super.dispose();
  }

  void _open() {
    c.loadLatest();
    c.fetchUnreadCount();
    Get.bottomSheet(const _BellPanel(), isScrollControlled: true);
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final t = ThemeController.to;
      final n = c.unreadCount.value;
      return Tooltip(
        message: 'Notifications, $n unread',
        child: GestureDetector(
          onTap: _open,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
            child: Stack(clipBehavior: Clip.none, children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                    color: t.surfaceVar,
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(color: t.border)),
                child: Icon(Icons.notifications_outlined,
                    color: t.textSec, size: 20),
              ),
              if (n > 0)
                Positioned(
                  right: -5,
                  top: -5,
                  child: Container(
                    constraints:
                        const BoxConstraints(minWidth: 18, minHeight: 18),
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    decoration: BoxDecoration(
                        color: AppColors.danger,
                        borderRadius: BorderRadius.circular(100),
                        border: Border.all(color: t.surface, width: 1.5)),
                    alignment: Alignment.center,
                    child: Text(n > 99 ? '99+' : '$n',
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w700)),
                  ),
                ),
            ]),
          ),
        ),
      );
    });
  }
}

/// The bell's panel: "Notifications" · Mark all as read · latest 10 · See all.
class _BellPanel extends StatelessWidget {
  const _BellPanel();

  @override
  Widget build(BuildContext context) {
    final c = NotificationController.to;
    return Obx(() {
      final t = ThemeController.to;
      final items = c.latest;
      return Container(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.75),
        decoration: BoxDecoration(
            color: t.surface,
            borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(24), topRight: Radius.circular(24))),
        child: SafeArea(
          top: false,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(height: 10),
            Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                    color: t.border, borderRadius: BorderRadius.circular(100))),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 8, 6),
              child: Row(children: [
                Expanded(
                    child: Text('Notifications',
                        style: AppTextStyles.headingSmall
                            .copyWith(color: t.textPrimary))),
                TextButton(
                  onPressed: c.unreadCount.value == 0 || c.markingAll.value
                      ? null
                      : () => c.markAll(),
                  child: const Text('Mark all as read'),
                ),
              ]),
            ),
            Divider(height: 1, color: t.border),
            Flexible(
              child: items.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(28),
                      child: Text(
                          c.latestLoading.value
                              ? 'Loading…'
                              : c.latestFailed.value
                                  ? 'Could not load your notifications.'
                                  : 'No notifications yet.',
                          style: AppTextStyles.bodySmall
                              .copyWith(color: t.textSec)),
                    )
                  : ListView.separated(
                      shrinkWrap: true,
                      itemCount: items.length,
                      separatorBuilder: (_, __) =>
                          Divider(height: 1, color: t.border),
                      itemBuilder: (_, i) {
                        final n = items[i];
                        final unread = !_isRead(n);
                        final when = _when(n);
                        final body = _body(n);
                        return InkWell(
                          onTap: () {
                            Get.back();
                            c.open(n);
                          },
                          child: Container(
                            color: unread
                                ? AppColors.accent.withOpacity(0.05)
                                : null,
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                            child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SizedBox(
                                    width: 14,
                                    child: unread
                                        ? Padding(
                                            padding:
                                                const EdgeInsets.only(top: 6),
                                            child: Container(
                                                width: 8,
                                                height: 8,
                                                decoration: const BoxDecoration(
                                                    color: AppColors.accent,
                                                    shape: BoxShape.circle)),
                                          )
                                        : null,
                                  ),
                                  Expanded(
                                    child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(notificationTitle(n),
                                              style: AppTextStyles.bodySmall
                                                  .copyWith(
                                                      color: t.textPrimary,
                                                      fontWeight: unread
                                                          ? FontWeight.w600
                                                          : FontWeight.w500)),
                                          if (body != null) ...[
                                            const SizedBox(height: 2),
                                            Text(body,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: AppTextStyles.caption
                                                    .copyWith(
                                                        color: t.textSec)),
                                          ],
                                          if (when != null) ...[
                                            const SizedBox(height: 2),
                                            Text(_timeAgo(when),
                                                style: AppTextStyles.caption
                                                    .copyWith(
                                                        color: t.textTert,
                                                        fontSize: 11)),
                                          ],
                                        ]),
                                  ),
                                ]),
                          ),
                        );
                      },
                    ),
            ),
            Divider(height: 1, color: t.border),
            TextButton(
              onPressed: () {
                Get.back();
                Get.to(() => const NotificationsPage(),
                    transition: Transition.cupertino);
              },
              child: const Text('See all'),
            ),
            const SizedBox(height: 4),
          ]),
        ),
      );
    });
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// NOTIFICATIONS PAGE — All / Unread, Type, From date, Reset, pages of 20
// ═══════════════════════════════════════════════════════════════════════════════
class NotificationsPage extends StatefulWidget {
  const NotificationsPage({super.key});
  @override
  State<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends State<NotificationsPage> {
  final c = NotificationController.to;

  @override
  void initState() {
    super.initState();
    c.attach(); // keeps the count fresh while the page is open
    c.page.value = 0;
    c.loadPage();
    c.fetchUnreadCount();
  }

  @override
  void dispose() {
    c.detach();
    super.dispose();
  }

  Future<void> _pickFrom() async {
    final now = DateTime.now();
    final current = DateTime.tryParse(c.dateFrom.value);
    final picked = await showDatePicker(
      context: context,
      initialDate: current ?? now,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 1),
      helpText: 'From date',
    );
    if (picked != null) {
      c.setDateFrom(DateFormat('yyyy-MM-dd').format(picked));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final t = ThemeController.to;
      final items = c.list;
      return Scaffold(
        backgroundColor: t.bg,
        appBar: SharedAppBar(
          title: 'Notifications',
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
                child:
                    Icon(Icons.arrow_back_rounded, color: t.textSec, size: 20),
              ),
            ),
          ),
        ),
        body: RefreshIndicator(
          onRefresh: () async {
            await c.loadPage();
            await c.fetchUnreadCount();
          },
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            children: [
              // ── Mark all read ──
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: c.unreadCount.value == 0 || c.markingAll.value
                      ? null
                      : () => c.markAll(reloadPage: true),
                  icon: c.markingAll.value
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.done_all_rounded, size: 18),
                  label: const Text('Mark all read'),
                ),
              ),
              // ── All / Unread ──
              Row(children: [
                _tab(t, 'all', 'All', null),
                const SizedBox(width: 8),
                _tab(t, 'unread', 'Unread',
                    c.unreadCount.value > 0 ? c.unreadCount.value : null),
              ]),
              const SizedBox(height: 12),
              // ── Type · From date · Reset ──
              _filters(t),
              const SizedBox(height: 14),
              if (c.loading.value && items.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(40),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (items.isEmpty)
                _empty(t)
              else ...[
                for (final n in items) _row(t, n),
                if (c.totalPages.value > 1) _pager(t),
              ],
            ],
          ),
        ),
      );
    });
  }

  Widget _tab(ThemeController t, String id, String label, int? badge) {
    final on = c.filter.value == id;
    return GestureDetector(
      onTap: () => c.setFilter(id),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: on ? AppColors.accent : t.surface,
          borderRadius: BorderRadius.circular(100),
          border: Border.all(color: on ? AppColors.accent : t.border),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(label,
              style: AppTextStyles.label.copyWith(
                  color: on ? Colors.white : t.textPrimary,
                  fontWeight: FontWeight.w600)),
          if (badge != null) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                  color: on ? Colors.white : AppColors.danger,
                  borderRadius: BorderRadius.circular(100)),
              child: Text('$badge',
                  style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: on ? AppColors.accent : Colors.white)),
            ),
          ],
        ]),
      ),
    );
  }

  Widget _filters(ThemeController t) {
    final from = DateTime.tryParse(c.dateFrom.value);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: t.surface,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: t.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Type', style: AppTextStyles.label.copyWith(color: t.textSec)),
        const SizedBox(height: 4),
        DropdownButtonFormField<String>(
          key: ValueKey('type-${c.type.value}'),
          value: c.type.value,
          isExpanded: true,
          dropdownColor: t.surface,
          decoration: _box(t),
          style: AppTextStyles.bodySmall.copyWith(color: t.textPrimary),
          items: [
            const DropdownMenuItem(value: '', child: Text('All Types')),
            ...kNotificationTypes.entries.map((e) => DropdownMenuItem(
                value: e.key,
                child: Text(e.value.label, overflow: TextOverflow.ellipsis))),
          ],
          onChanged: (v) => c.setType(v ?? ''),
        ),
        const SizedBox(height: 10),
        Text('From Date',
            style: AppTextStyles.label.copyWith(color: t.textSec)),
        const SizedBox(height: 4),
        Row(children: [
          Expanded(
            child: GestureDetector(
              onTap: _pickFrom,
              child: InputDecorator(
                decoration: _box(t).copyWith(
                    suffixIcon: Icon(Icons.calendar_today_rounded,
                        size: 16, color: t.textSec)),
                child: Text(
                    from == null
                        ? 'dd-mm-yyyy'
                        : DateFormat('dd-MM-yyyy').format(from),
                    style: AppTextStyles.bodySmall.copyWith(
                        color: from == null ? t.textTert : t.textPrimary)),
              ),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
              onPressed: c.resetFilters, child: const Text('Reset Filters')),
        ]),
        const SizedBox(height: 2),
        Text('UTC midnight cutoff',
            style: AppTextStyles.caption
                .copyWith(color: t.textTert, fontSize: 11)),
      ]),
    );
  }

  InputDecoration _box(ThemeController t) => InputDecoration(
        isDense: true,
        filled: true,
        fillColor: t.surfaceVar,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: BorderSide(color: t.border)),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: BorderSide(color: t.border)),
      );

  Widget _empty(ThemeController t) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 48),
        child: Column(children: [
          Icon(Icons.notifications_none_rounded, size: 44, color: t.textTert),
          const SizedBox(height: 10),
          Text('No notifications',
              style: AppTextStyles.headingSmall.copyWith(color: t.textPrimary)),
          const SizedBox(height: 4),
          Text(
              c.filter.value == 'unread'
                  ? 'You have no unread notifications.'
                  : 'You have no notifications yet.',
              style: AppTextStyles.bodySmall.copyWith(color: t.textSec)),
        ]),
      );

  Widget _row(ThemeController t, Map<String, dynamic> n) {
    final unread = !_isRead(n);
    final type = _typeOf(n);
    final tone = _toneColor(type);
    final when = _when(n);
    final body = _body(n);
    return GestureDetector(
      onTap: () => c.open(n),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: unread ? AppColors.accent.withOpacity(0.05) : t.surface,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(
              color: unread ? AppColors.accent.withOpacity(0.3) : t.border),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
                color: tone.withOpacity(0.12), shape: BoxShape.circle),
            child: Icon(Icons.notifications_rounded, size: 17, color: tone),
          ),
          const SizedBox(width: 10),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(notificationTitle(n),
                  style: AppTextStyles.bodySmall.copyWith(
                      color: t.textPrimary,
                      fontWeight: unread ? FontWeight.w600 : FontWeight.w500)),
              if (when != null)
                Text(DateFormat('dd MMM yyyy, hh:mm a').format(when),
                    style: AppTextStyles.caption
                        .copyWith(color: t.textTert, fontSize: 11)),
              if (body != null) ...[
                const SizedBox(height: 4),
                Text(body,
                    style: AppTextStyles.caption.copyWith(color: t.textSec)),
              ],
            ]),
          ),
          if (unread)
            Padding(
              padding: const EdgeInsets.only(left: 6, top: 4),
              child: Container(
                  width: 8,
                  height: 8,
                  decoration: const BoxDecoration(
                      color: AppColors.accent, shape: BoxShape.circle)),
            ),
        ]),
      ),
    );
  }

  Widget _pager(ThemeController t) {
    final p = c.page.value;
    final last = c.totalPages.value - 1;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(children: [
        OutlinedButton(
            onPressed: p == 0 ? null : () => c.goToPage(p - 1),
            child: const Text('← Previous')),
        Expanded(
          child: Text(
              'Page ${p + 1} of ${c.totalPages.value}'
              '${c.total.value > 0 ? ' · ${c.total.value} total' : ''}',
              textAlign: TextAlign.center,
              style: AppTextStyles.caption.copyWith(color: t.textSec)),
        ),
        OutlinedButton(
            onPressed: p >= last ? null : () => c.goToPage(p + 1),
            child: const Text('Next →')),
      ]),
    );
  }
}
