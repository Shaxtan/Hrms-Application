import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shimmer/shimmer.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/shared_widgets.dart';
import '../controllers/dashboard_controller.dart';
import 'add_employee_page.dart';
import 'approvals_page.dart';
import 'login_page.dart';
import 'employee_list_page.dart';
import 'employee_controller.dart';
import 'employee_edit_page.dart';
import 'profile_page.dart';
import 'notifications_page.dart';
// Check In / Out and My Attendance — AttendanceController, AttendancePage and
// MyAttendanceController — now live in attendance_page.dart, matched to the web
// portal (photo with every punch, location, my own day, the month ledger).
import 'attendance_page.dart';

// ═══════════════════════════════════════════════════════════════════════════════
// MAIN SHELL
// ═══════════════════════════════════════════════════════════════════════════════
class MainShell extends StatefulWidget {
  const MainShell({super.key});
  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _selectedIndex = 0;
  bool _sidebarOpen = false;

  void openSidebar() => setState(() => _sidebarOpen = true);

  static const _navItems = [
    (Icons.dashboard_rounded, Icons.dashboard_outlined, 'Dashboard'),
    (Icons.people_rounded, Icons.people_outline_rounded, 'Employees'),
    (Icons.person_add_rounded, Icons.person_add_outlined, 'Add'),
    (Icons.approval_rounded, Icons.approval_outlined, 'Approvals'),
    (Icons.access_time_rounded, Icons.access_time_outlined, 'Attendance'),
  ];

  late final List<Widget> _pages;

  @override
  void initState() {
    super.initState();
    SidebarOpener.register(openSidebar);
    TabSwitcher.register((i) => setState(() => _selectedIndex = i));
    // Both are permanent, so after a logout they are still registered when the
    // next session builds this shell. Reset them explicitly rather than rely
    // on Get.put, which leaves an existing registration in place — the new
    // user would otherwise start on the previous user's data.
    if (Get.isRegistered<AttendanceController>()) {
      Get.find<AttendanceController>().resetForNewSession();
    } else {
      Get.put(AttendanceController(), permanent: true);
    }
    if (Get.isRegistered<EmployeeController>()) {
      Get.find<EmployeeController>().resetForNewSession();
    } else {
      Get.put(EmployeeController(), permanent: true);
    }
    // Your photo for the app bar, the sidebar and the profile sheet.
    if (Get.isRegistered<MyProfileController>()) {
      Get.find<MyProfileController>().resetForNewSession();
    } else {
      Get.put(MyProfileController(), permanent: true); // reads your record
    }
    _pages = [
      const DashboardPage(),
      const EmployeeListPage(),
      const AddEmployeePage(),
      const ApprovalsPage(),
      const AttendancePage(),
    ];
  }

  @override
  void dispose() {
    SidebarOpener.unregister();
    TabSwitcher.unregister();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Read theme once — no Obx here; Scaffold bg is static per build
    final t = ThemeController.to;
    return Scaffold(
      backgroundColor: t.bg,
      body: Stack(children: [
        Column(children: [
          Expanded(
              child: IndexedStack(index: _selectedIndex, children: _pages)),
          _BottomNav(
            selectedIndex: _selectedIndex,
            items: _navItems,
            onTap: (i) => setState(() => _selectedIndex = i),
          ),
        ]),
        if (_sidebarOpen) ...[
          GestureDetector(
            onTap: () => setState(() => _sidebarOpen = false),
            child: Container(color: Colors.black54),
          ),
          _Sidebar(
            onClose: () => setState(() => _sidebarOpen = false),
            onNav: (i) => setState(() {
              _selectedIndex = i;
              _sidebarOpen = false;
            }),
            onProfile: () {
              setState(() => _sidebarOpen = false);
              Get.to(() => const ProfilePage(),
                  transition: Transition.cupertino);
            },
          ),
        ],
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// BOTTOM NAV
// ═══════════════════════════════════════════════════════════════════════════════
class _BottomNav extends StatelessWidget {
  final int selectedIndex;
  final List<(IconData, IconData, String)> items;
  final void Function(int) onTap;
  const _BottomNav({
    required this.selectedIndex,
    required this.items,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    // Obx only here so border/bg update on theme toggle
    return Obx(() {
      final t = ThemeController.to;
      return Container(
        decoration: BoxDecoration(
          color: t.surface,
          border: Border(top: BorderSide(color: t.border)),
          boxShadow: [
            BoxShadow(
                color: Colors.black.withOpacity(0.06),
                blurRadius: 12,
                offset: const Offset(0, -2))
          ],
        ),
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: 62,
            child: Row(
                children: List.generate(items.length, (i) {
              final item = items[i];
              final sel = selectedIndex == i;
              if (i == 2) {
                return Expanded(
                  child: GestureDetector(
                    onTap: () => onTap(i),
                    behavior: HitTestBehavior.opaque,
                    child: Center(
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        width: 52,
                        height: 52,
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                              colors: [Color(0xFF4F46E5), Color(0xFF7C3AED)],
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight),
                          borderRadius: BorderRadius.circular(16),
                          boxShadow: [
                            BoxShadow(
                                color: AppColors.accent
                                    .withOpacity(sel ? 0.45 : 0.25),
                                blurRadius: sel ? 14 : 8,
                                offset: const Offset(0, 4))
                          ],
                        ),
                        child: Icon(sel ? item.$1 : item.$2,
                            color: Colors.white, size: 24),
                      ),
                    ),
                  ),
                );
              }
              return Expanded(
                child: GestureDetector(
                  onTap: () => onTap(i),
                  behavior: HitTestBehavior.opaque,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 5),
                        decoration: BoxDecoration(
                            color: sel
                                ? AppColors.accentLight
                                : Colors.transparent,
                            borderRadius:
                                BorderRadius.circular(AppRadius.full)),
                        child: Icon(sel ? item.$1 : item.$2,
                            color: sel ? AppColors.accent : t.textTert,
                            size: 21),
                      ),
                      const SizedBox(height: 2),
                      Text(item.$3,
                          style: AppTextStyles.caption.copyWith(
                              fontSize: 9.5,
                              color: sel ? AppColors.accent : t.textTert,
                              fontWeight:
                                  sel ? FontWeight.w600 : FontWeight.w400)),
                    ],
                  ),
                ),
              );
            })),
          ),
        ),
      );
    });
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// SIDEBAR — no Obx wrapper; reads t/auth directly in build()
// ═══════════════════════════════════════════════════════════════════════════════
class _Sidebar extends StatelessWidget {
  final VoidCallback onClose;
  final void Function(int) onNav;
  final VoidCallback onProfile;
  const _Sidebar({
    required this.onClose,
    required this.onNav,
    required this.onProfile,
  });

  static const _items = [
    (Icons.dashboard_rounded, 'Dashboard', 0, AppColors.accent),
    (Icons.people_rounded, 'Employees', 1, AppColors.info),
    (Icons.person_add_rounded, 'Add Employee', 2, AppColors.success),
    (Icons.approval_rounded, 'Approvals', 3, AppColors.warning),
    (Icons.access_time_rounded, 'Attendance', 4, AppColors.primary),
  ];

  @override
  Widget build(BuildContext context) {
    final auth = Get.find<AuthController>();
    final t = ThemeController.to;
    return Positioned(
      top: 0,
      left: 0,
      bottom: 0,
      width: 280,
      child: Container(
        decoration: BoxDecoration(
          color: t.surface,
          boxShadow: [
            BoxShadow(
                color: Colors.black.withOpacity(0.25),
                blurRadius: 24,
                offset: const Offset(4, 0))
          ],
        ),
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header — dark gradient always
              Container(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                      colors: [Color(0xFF1E293B), Color(0xFF312E81)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight),
                ),
                child: Row(children: [
                  // Your photo; the initials when there is none
                  MyPhotoAvatar(
                    size: 48,
                    ringColor: Colors.white.withOpacity(0.35),
                    fallback: Obx(() => CircleAvatar(
                          radius: 24,
                          backgroundColor: Colors.white.withOpacity(0.2),
                          child: Text(
                              auth.userInitials.value.isNotEmpty
                                  ? auth.userInitials.value
                                  : 'U',
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 16)),
                        )),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Obx(() => Text(auth.userName.value,
                            style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                                fontSize: 15),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis)),
                        Obx(() => Text(auth.roleDisplay,
                            style: TextStyle(
                                color: Colors.white.withOpacity(0.65),
                                fontSize: 12))),
                      ])),
                  GestureDetector(
                    onTap: onClose,
                    child: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(8)),
                        child: const Icon(Icons.close_rounded,
                            color: Colors.white, size: 16)),
                  ),
                ]),
              ),

              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                child: Obx(() => Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                          color: AppColors.accentLight,
                          borderRadius: BorderRadius.circular(AppRadius.full)),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        const Icon(Icons.business_rounded,
                            size: 12, color: AppColors.accent),
                        const SizedBox(width: 5),
                        // A long company name ("… PRIVATE LIMITED") used to
                        // push past the sidebar's edge ("RIGHT OVERFLOWED").
                        // It now shrinks to fit and ends with "…"; a
                        // long-press shows the whole name.
                        Flexible(
                          child: Tooltip(
                            message: auth.companyName.value,
                            child: Text(auth.companyName.value,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                softWrap: false,
                                style: AppTextStyles.caption.copyWith(
                                    color: AppColors.accent,
                                    fontWeight: FontWeight.w600)),
                          ),
                        ),
                      ]),
                    )),
              ),

              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                child: Divider(color: t.border),
              ),

              Expanded(
                child: ListView(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  children: [
                    _sectionLabel('MAIN MENU', t),
                    ..._items.map((item) => _SidebarTile(
                          icon: item.$1,
                          label: item.$2,
                          color: item.$4,
                          t: t,
                          onTap: () => onNav(item.$3),
                        )),
                    const SizedBox(height: 16),
                    _sectionLabel('ACCOUNT', t),
                    _SidebarTile(
                        icon: Icons.person_outline_rounded,
                        label: 'My Profile',
                        color: t.textSec,
                        t: t,
                        onTap: onProfile),
                    _SidebarTile(
                        icon: t.isDark
                            ? Icons.light_mode_rounded
                            : Icons.dark_mode_rounded,
                        label: t.isDark ? 'Light Mode' : 'Dark Mode',
                        color: t.textSec,
                        t: t,
                        onTap: () {
                          ThemeController.to.toggle();
                          onClose();
                        }),
                    _SidebarTile(
                        icon: Icons.help_outline_rounded,
                        label: 'Help & Support',
                        color: t.textSec,
                        t: t,
                        onTap: () {}),
                  ],
                ),
              ),

              Padding(
                padding: const EdgeInsets.all(16),
                child: GestureDetector(
                  onTap: () {
                    onClose();
                    Get.find<AuthController>().logout();
                  },
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppColors.dangerLight,
                      borderRadius: BorderRadius.circular(AppRadius.lg),
                      border:
                          Border.all(color: AppColors.danger.withOpacity(0.25)),
                    ),
                    child: Row(children: [
                      const Icon(Icons.logout_rounded,
                          color: AppColors.danger, size: 18),
                      const SizedBox(width: 10),
                      Text('Sign out',
                          style: AppTextStyles.bodyMedium.copyWith(
                              color: AppColors.danger,
                              fontWeight: FontWeight.w600)),
                    ]),
                  ),
                ),
              ),
              // ── Version footer ─────────────────────────────────────────
              Container(
                width: double.infinity,
                color: t.surfaceVar,
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Center(
                  child: Text(
                    'v 4.1',
                    style: AppTextStyles.caption.copyWith(
                        color: t.textSec,
                        fontSize: 11,
                        letterSpacing: 1,
                        fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionLabel(String label, ThemeController t) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
        child: Text(label,
            style: AppTextStyles.caption.copyWith(
                color: t.textTert,
                letterSpacing: 1,
                fontWeight: FontWeight.w600)),
      );
}

class _SidebarTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
  final ThemeController t;
  const _SidebarTile({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
    required this.t,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        child: Row(children: [
          Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                  color: color.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(AppRadius.sm)),
              child: Icon(icon, color: color, size: 17)),
          const SizedBox(width: 12),
          Expanded(
              child: Text(label,
                  style: AppTextStyles.bodyMedium.copyWith(
                      color: t.textPrimary, fontWeight: FontWeight.w500))),
          Icon(Icons.chevron_right_rounded, size: 16, color: t.textTert),
        ]),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// DASHBOARD PAGE — no outer Obx; sub-widgets handle their own reactivity
// ═══════════════════════════════════════════════════════════════════════════════
class DashboardPage extends StatelessWidget {
  const DashboardPage({super.key});

  @override
  Widget build(BuildContext context) {
    final ctrl = Get.put(DashboardController());
    // Wrap the entire scaffold in Obx so backgroundColor and all t.* values
    // rebuild whenever the theme toggles — without this the page background
    // stays frozen to whatever colour was active at first build.
    return Obx(() {
      final t = ThemeController.to;
      return Scaffold(
        backgroundColor: t.bg,
        body: CustomScrollView(slivers: [
          _DashboardSliverAppBar(),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            sliver: SliverList(
                delegate: SliverChildListDelegate([
              const SizedBox(height: 16),
              // ── Workforce Stats Grid ─────────────────────────────────────
              Obx(() => ctrl.workforce.value != null
                  ? _WorkforceStatsGrid(ctrl: ctrl)
                  : const SizedBox.shrink()),
              const SizedBox(height: 16),
              // ── Secondary KPI Row ────────────────────────────────────────
              Obx(() => ctrl.workforce.value != null
                  ? _SecondaryKpiRow(ctrl: ctrl)
                  : const SizedBox.shrink()),
              const SizedBox(height: 16),
              // ── Supervisor Pipeline (if available) ───────────────────────
              Obx(() => ctrl.supervisorMetrics.value != null
                  ? _HeroCards(ctrl: ctrl)
                  : const SizedBox.shrink()),
              const SizedBox(height: 16),
              // ── Employee Quick List ──────────────────────────────────────
              const _EmployeeQuickList(),
              const SizedBox(height: 16),
              // ── Recent Onboarding ────────────────────────────────────────
              Obx(() => ctrl.recentOnboarding.isNotEmpty
                  ? _RecentOnboardingSection(ctrl: ctrl)
                  : const SizedBox.shrink()),
              const SizedBox(height: 16),
              // ── Pending Approvals ────────────────────────────────────────
              Obx(() => ctrl.pendingApprovals.isNotEmpty
                  ? _PendingTile(ctrl: ctrl)
                  : const SizedBox.shrink()),
              const SizedBox(height: 80),
            ])),
          ),
        ]),
      );
    });
  }
}

// ── Dashboard loading skeleton — shimmer placeholders matching the stat grid ──
class _DashboardSkeleton extends StatelessWidget {
  const _DashboardSkeleton();

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    Widget box(double h, {double? w, double r = AppRadius.lg}) => Container(
        height: h,
        width: w,
        decoration: BoxDecoration(
            color: t.surface, borderRadius: BorderRadius.circular(r)));
    return Shimmer.fromColors(
      baseColor: t.surface,
      highlightColor: t.surfaceVar,
      child: Column(children: [
        Row(children: [
          Expanded(child: box(96)),
          const SizedBox(width: 10),
          Expanded(child: box(96)),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: box(96)),
          const SizedBox(width: 10),
          Expanded(child: box(96)),
        ]),
        const SizedBox(height: 16),
        box(64),
      ]),
    );
  }
}

// ── Dashboard SliverAppBar ─────────────────────────────────────────────────────
class _DashboardSliverAppBar extends StatelessWidget {
  void _showProfileSheet() {
    final auth = Get.find<AuthController>();
    Get.bottomSheet(
      Builder(builder: (ctx) {
        final t = ThemeController.to;
        return Container(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 36),
          decoration: BoxDecoration(
              color: t.surface,
              borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(24), topRight: Radius.circular(24))),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                    color: t.border, borderRadius: BorderRadius.circular(100))),
            const SizedBox(height: 24),
            MyPhotoAvatar(
              size: 72,
              ringColor: AppColors.accentLight,
              fallback: Obx(() => CircleAvatar(
                  radius: 36,
                  backgroundColor: AppColors.accentLight,
                  child: Text(auth.userInitials.value,
                      style: AppTextStyles.displayMedium
                          .copyWith(color: AppColors.accent, fontSize: 24)))),
            ),
            const SizedBox(height: 12),
            Obx(() => Text(auth.userName.value,
                style: AppTextStyles.headingMedium
                    .copyWith(color: t.textPrimary))),
            const SizedBox(height: 4),
            Obx(() => Text(auth.roleDisplay,
                style: AppTextStyles.bodySmall.copyWith(color: t.textSec))),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: () {
                Get.back();
                Get.to(() => const ProfilePage());
              },
              icon: const Icon(Icons.badge_rounded, size: 16),
              label: const Text('View ID Card & Profile'),
              style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.accent,
                  side: const BorderSide(color: AppColors.accent),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.md)),
                  padding:
                      const EdgeInsets.symmetric(vertical: 12, horizontal: 16)),
            ),
            const SizedBox(height: 10),
            SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: () {
                    Get.back();
                    auth.logout();
                  },
                  icon: const Icon(Icons.logout_rounded, size: 18),
                  label: const Text('Sign out'),
                  style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.danger,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadius.md)),
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      elevation: 0),
                )),
          ]),
        );
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Obx here so app bar bg/text reacts to theme toggle
    return Obx(() {
      final t = ThemeController.to;
      final auth = Get.find<AuthController>();
      return SliverAppBar(
        pinned: true,
        floating: false,
        backgroundColor: t.surface,
        elevation: 0,
        scrolledUnderElevation: 0,
        automaticallyImplyLeading: false,
        toolbarHeight: 64,
        leading: Padding(
          padding: const EdgeInsets.all(10),
          child: GestureDetector(
            onTap: SidebarOpener.open,
            child: Container(
              decoration: BoxDecoration(
                  color: t.surfaceVar,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(color: t.border)),
              child: Icon(Icons.menu_rounded, color: t.textSec, size: 20),
            ),
          ),
        ),
        title: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(
              auth.companyName.value.isNotEmpty
                  ? auth.companyName.value
                  : 'My Operations',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.headingMedium.copyWith(color: t.textPrimary),
              textAlign: TextAlign.center),
          Text(
              auth.roleDisplay.isNotEmpty
                  ? '${auth.roleDisplay} Dashboard'
                  : 'Supervisor Dashboard',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.caption.copyWith(color: t.textSec),
              textAlign: TextAlign.center),
        ]),
        centerTitle: true,
        titleSpacing: 0,
        actions: [
          // The portal's bell: unread count, latest 10, Mark all, See all.
          const NotificationBell(),
          const ThemeToggleButton(),
          GestureDetector(
            onTap: _showProfileSheet,
            child: Padding(
              padding: const EdgeInsets.only(right: 14),
              child: MyPhotoAvatar(
                size: 34,
                ringColor: AppColors.accentLight,
                fallback: CircleAvatar(
                    radius: 17,
                    backgroundColor: AppColors.accentLight,
                    child: Text(
                        auth.userInitials.value.isNotEmpty
                            ? auth.userInitials.value
                            : 'U',
                        style: AppTextStyles.headingSmall
                            .copyWith(color: AppColors.accent, fontSize: 12))),
              ),
            ),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, color: t.border),
        ),
      );
    });
  }
}

// ── Employee Quick List ────────────────────────────────────────────────────────
// FIX: removed `required this.t` constructor param; t is read locally in build()
class _EmployeeQuickList extends StatelessWidget {
  const _EmployeeQuickList();

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final empCtrl = Get.find<EmployeeController>();
    return Container(
      decoration: BoxDecoration(
          color: t.surface,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: t.border),
          boxShadow: t.cardShadow),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text('My Employees',
                      style: AppTextStyles.headingSmall
                          .copyWith(color: t.textPrimary)),
                  Obx(() => Text(
                      '${empCtrl.employees.length} total across your branches',
                      style:
                          AppTextStyles.caption.copyWith(color: t.textTert))),
                ])),
            GestureDetector(
              onTap: () => TabSwitcher.switchTo(1),
              child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                      color: AppColors.accentLight,
                      borderRadius: BorderRadius.circular(AppRadius.full)),
                  child: Text('View all',
                      style: AppTextStyles.caption.copyWith(
                          color: AppColors.accent,
                          fontWeight: FontWeight.w600))),
            ),
          ]),
        ),
        Divider(height: 1, color: t.border),
        Obx(() => Column(
              children: empCtrl.employees
                  .take(4)
                  .map((emp) => _QuickEmpRow(emp: emp, t: t))
                  .toList(),
            )),
      ]),
    );
  }
}

class _QuickEmpRow extends StatelessWidget {
  final dynamic emp;
  final ThemeController t;
  const _QuickEmpRow({required this.emp, required this.t});

  static const _typeMap = <String, (Color, String)>{
    'CONTRACT': (AppColors.accent, 'Contractual'),
    'NAPS': (AppColors.info, 'NAPS'),
    'FULL_TIME': (AppColors.success, 'Staff'),
    'INTERN': (AppColors.warning, 'Intern'),
  };

  @override
  Widget build(BuildContext context) {
    final tc = _typeMap[emp.employmentType as String?] ??
        (AppColors.textSecondary, emp.employmentType as String? ?? '');
    return Column(children: [
      InkWell(
        onTap: () => Get.to(() => EmployeeEditPage(employeeId: emp.id as int),
            transition: Transition.cupertino),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          child: Row(children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                  gradient: const LinearGradient(
                      colors: [Color(0xFF4F46E5), Color(0xFF7C3AED)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight),
                  borderRadius: BorderRadius.circular(12)),
              child: Center(
                  child: Text(emp.initials as String,
                      style: AppTextStyles.headingSmall
                          .copyWith(color: Colors.white, fontSize: 13))),
            ),
            const SizedBox(width: 12),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(emp.fullName as String,
                      style: AppTextStyles.bodySmall.copyWith(
                          fontWeight: FontWeight.w600, color: t.textPrimary)),
                  const SizedBox(height: 2),
                  Row(children: [
                    Text(emp.employeeCode as String,
                        style: AppTextStyles.caption.copyWith(
                            color: t.textTert,
                            fontFamily: 'monospace',
                            fontSize: 10)),
                    if (emp.designation != null) ...[
                      const SizedBox(width: 8),
                      Flexible(
                          child: Text(emp.designation as String,
                              style: AppTextStyles.caption
                                  .copyWith(color: t.textSec, fontSize: 11),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis)),
                    ],
                  ]),
                ])),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                  color: tc.$1.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(AppRadius.full)),
              child: Text(tc.$2,
                  style: AppTextStyles.caption.copyWith(
                      color: tc.$1, fontSize: 10, fontWeight: FontWeight.w600)),
            ),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right_rounded, size: 16, color: t.textTert),
          ]),
        ),
      ),
      Divider(height: 1, color: t.border),
    ]);
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// UNIFIED STAT CARD
// Fixed height (110) ensures all cards in a row are identical in dimension
// regardless of title length or subtitle presence.
// FIX: added `borderColor` parameter (used by _WorkforceStatsGrid)
// ═══════════════════════════════════════════════════════════════════════════════
class _StatCard extends StatelessWidget {
  final String title;
  final String value;
  final String subtitle;
  final IconData icon;
  final Color color;
  final Color borderColor;
  final ThemeController t;

  const _StatCard({
    required this.title,
    required this.value,
    required this.subtitle,
    required this.icon,
    required this.color,
    required this.borderColor,
    required this.t,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 110, // ← fixed height: all stat cards are the same dimension
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: t.border),
        boxShadow: t.cardShadow,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // Colour accent bar — uses borderColor to identify metric category
        Container(
            height: 3,
            width: 40,
            decoration: BoxDecoration(
                color: borderColor,
                borderRadius: BorderRadius.circular(AppRadius.full))),
        const SizedBox(height: 10),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.caption.copyWith(
                        color: t.textSec,
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        height: 1.3)),
                const SizedBox(height: 4),
                Text(value,
                    style: AppTextStyles.numericLarge.copyWith(
                        color: t.textPrimary,
                        fontSize: 28,
                        fontWeight: FontWeight.w700)),
                if (subtitle.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.caption
                          .copyWith(color: t.textTert, fontSize: 10)),
                ],
              ])),
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: color.withOpacity(0.1),
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Icon(icon, color: color, size: 20),
          ),
        ]),
      ]),
    );
  }
}

// ── Workforce Stats Grid ───────────────────────────────────────────────────────
// 7 cards in a 2-column grid. The last card (Deactivated) gets a matching
// spacer column so it aligns with cards above instead of stretching full-width.
class _WorkforceStatsGrid extends StatelessWidget {
  final DashboardController ctrl;
  const _WorkforceStatsGrid({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final w = ctrl.workforce.value!;
    return Column(children: [
      // Row 1: Total, Deployed, Unassigned, Pending Onboarding
      Row(children: [
        Expanded(
            child: _StatCard(
                title: 'Total Workforce',
                value: w.totalEmployees.toString(),
                subtitle: '${w.working} working',
                icon: Icons.people_rounded,
                color: AppColors.accent,
                borderColor: AppColors.accent,
                t: t)),
        const SizedBox(width: 10),
        Expanded(
            child: _StatCard(
                title: 'Deployed',
                value: w.deployed.toString(),
                subtitle: 'Billable',
                icon: Icons.business_center_rounded,
                color: AppColors.success,
                borderColor: AppColors.success,
                t: t)),
      ]),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(
            child: _StatCard(
                title: 'Unassigned',
                value: w.unassigned.toString(),
                subtitle: '${w.unassignedPct.toStringAsFixed(0)}% of working',
                icon: Icons.warning_amber_rounded,
                color: AppColors.warning,
                borderColor: AppColors.warning,
                t: t)),
        const SizedBox(width: 10),
        Expanded(
            child: _StatCard(
                title: 'Pending Onboarding',
                value: w.pendingOnboarding.toString(),
                subtitle: 'Awaiting approval',
                icon: Icons.schedule_rounded,
                color: AppColors.info,
                borderColor: AppColors.info,
                t: t)),
      ]),
      const SizedBox(height: 10),
      // Row 2: Pending Salary, Rejected, Deactivated
      Row(children: [
        Expanded(
            child: _StatCard(
                title: 'Pending Salary Setup',
                value: w.pendingSalarySetup.toString(),
                subtitle: 'Awaiting compensation',
                icon: Icons.attach_money_rounded,
                color: const Color(0xFFD97706),
                borderColor: const Color(0xFFD97706),
                t: t)),
        const SizedBox(width: 10),
        Expanded(
            child: _StatCard(
                title: 'Rejected',
                value: w.rejected.toString(),
                subtitle: '',
                icon: Icons.cancel_outlined,
                color: AppColors.danger,
                borderColor: AppColors.danger,
                t: t)),
      ]),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(
            child: _StatCard(
                title: 'Deactivated',
                value: w.deactivated.toString(),
                subtitle: '',
                icon: Icons.person_off_rounded,
                color: const Color(0xFF6B7280),
                borderColor: const Color(0xFF6B7280),
                t: t)),
        const Expanded(child: SizedBox()), // spacer
      ]),
    ]);
  }
}

// ── Secondary KPI Row ──────────────────────────────────────────────────────────
// Five compact metric tiles in a horizontal scroll — same card decoration as
// _StatCard (border, shadow, accent bar) so they sit in the same design system.
class _SecondaryKpiRow extends StatelessWidget {
  final DashboardController ctrl;
  const _SecondaryKpiRow({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final w = ctrl.workforce.value!;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      child: Row(children: [
        _MiniStatCard(
            value: '${w.working}',
            label: 'Working',
            icon: Icons.people_outline_rounded,
            color: AppColors.accent,
            t: t),
        const SizedBox(width: 10),
        _MiniStatCard(
            value: '${w.unassignedPct.toStringAsFixed(0)}%',
            label: 'Unassigned Ratio',
            icon: Icons.pie_chart_outline_rounded,
            color: AppColors.warning,
            t: t),
        const SizedBox(width: 10),
        _MiniStatCard(
            value: '${w.onProbation}',
            label: 'On Probation',
            icon: Icons.hourglass_top_rounded,
            color: const Color(0xFF7C3AED),
            t: t),
        const SizedBox(width: 10),
        _MiniStatCard(
            value: '${w.newJoinersThisMonth}',
            label: 'New Joiners (mo.)',
            icon: Icons.person_add_outlined,
            color: AppColors.success,
            t: t),
        const SizedBox(width: 10),
        _MiniStatCard(
            value: '${w.exitsThisMonth}',
            label: 'Exits (mo.)',
            icon: Icons.exit_to_app_rounded,
            color: AppColors.danger,
            t: t),
      ]),
    );
  }
}

/// Compact variant of _StatCard for secondary KPI tiles.
/// Fixed height (90) and width (110) keeps all mini cards identical.
// FIX: restored as a clean standalone class (was broken / merged with duplicate _StatCard)
class _MiniStatCard extends StatelessWidget {
  final String value;
  final String label;
  final IconData icon;
  final Color color;
  final ThemeController t;

  const _MiniStatCard({
    required this.value,
    required this.label,
    required this.icon,
    required this.color,
    required this.t,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 110,
      height: 90, // ← fixed height: all mini cards are the same dimension
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: t.border),
        boxShadow: t.cardShadow,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
            height: 3,
            width: 32,
            decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(AppRadius.full))),
        const SizedBox(height: 8),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
              child: Text(value,
                  style: AppTextStyles.numericLarge.copyWith(
                      color: t.textPrimary,
                      fontSize: 22,
                      fontWeight: FontWeight.w700))),
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: color.withOpacity(0.1),
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Icon(icon, color: color, size: 14),
          ),
        ]),
        const SizedBox(height: 4),
        Text(label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyles.caption
                .copyWith(color: t.textSec, fontSize: 10, height: 1.3)),
      ]),
    );
  }
}

class _HeroCards extends StatelessWidget {
  final DashboardController ctrl;
  const _HeroCards({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    final me = ctrl.supervisorMetrics.value!;
    return Column(children: [
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
            color: t.surface,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: t.border),
            boxShadow: t.cardShadow),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
              height: 3,
              decoration: BoxDecoration(
                  gradient: AppColors.accentGradient,
                  borderRadius: BorderRadius.circular(AppRadius.full))),
          const SizedBox(height: 12),
          Row(children: [
            Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                    color: AppColors.accentLight,
                    borderRadius: BorderRadius.circular(AppRadius.sm)),
                child: const Icon(Icons.emoji_events_rounded,
                    color: AppColors.accent, size: 16)),
            const SizedBox(width: 10),
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('My Onboarding Pipeline',
                  style: AppTextStyles.headingSmall
                      .copyWith(color: t.textPrimary)),
              Text('Lifetime — hires you raised',
                  style: AppTextStyles.caption.copyWith(color: t.textTert)),
            ]),
          ]),
          const SizedBox(height: 16),
          Row(children: [
            _mini(me.onboarded.toString(), 'Total Raised', t.textPrimary, t),
            _mini(
                me.pending.toString(), 'Pending', AppColors.pipelinePending, t),
            _mini(me.approved.toString(), 'Approved',
                AppColors.pipelineApproved, t),
            _mini(me.rejected.toString(), 'Rejected',
                AppColors.pipelineRejected, t),
          ]),
          const SizedBox(height: 12),
          PipelineStatusBar(
              total: me.onboarded,
              approved: me.approved,
              pending: me.pending,
              rejected: me.rejected),
          const SizedBox(height: 8),
          if (me.onboarded > 0)
            Row(children: [
              _dot(AppColors.pipelineApproved, 'Approved ${me.approved}'),
              const SizedBox(width: 12),
              _dot(AppColors.pipelinePending, 'Pending ${me.pending}'),
              const SizedBox(width: 12),
              _dot(AppColors.pipelineRejected, 'Rejected ${me.rejected}'),
            ]),
          const SizedBox(height: 12),
          Divider(height: 1, color: t.border),
          const SizedBox(height: 12),
          Row(children: [
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${(me.approvalRate * 100).toStringAsFixed(1)}%',
                  style: AppTextStyles.numericLarge
                      .copyWith(color: AppColors.accent)),
              Text('Approval Rate',
                  style: AppTextStyles.caption.copyWith(color: t.textSec)),
            ]),
            const SizedBox(width: 12),
            Expanded(
                child: Text('Approved out of total raised; pending included.',
                    style: AppTextStyles.caption.copyWith(color: t.textTert))),
          ]),
        ]),
      ),
      const SizedBox(height: 10),
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
            color: t.surface,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: t.border),
            boxShadow: t.cardShadow),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
              height: 3,
              decoration: BoxDecoration(
                  color: AppColors.info,
                  borderRadius: BorderRadius.circular(AppRadius.full))),
          const SizedBox(height: 12),
          Row(children: [
            Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                    color: AppColors.infoLight,
                    borderRadius: BorderRadius.circular(AppRadius.sm)),
                child: const Icon(Icons.shield_outlined,
                    color: AppColors.info, size: 16)),
            const SizedBox(width: 10),
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('My Managed Workforce',
                  style: AppTextStyles.headingSmall
                      .copyWith(color: t.textPrimary)),
              Text('Current — employees in your branches',
                  style: AppTextStyles.caption.copyWith(color: t.textTert)),
            ]),
          ]),
          const SizedBox(height: 12),
          Text(me.managedWorkforce.toString(),
              style: AppTextStyles.numericLarge
                  .copyWith(color: AppColors.info, fontSize: 36)),
          Text('Managed workforce',
              style: AppTextStyles.caption.copyWith(color: t.textSec)),
          if (me.clientNames.isNotEmpty || me.branchNames.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, children: [
              ...me.clientNames.map((n) => _chip(n, t)),
              ...me.branchNames.map((n) => _chip(n, t)),
            ]),
          ],
        ]),
      ),
    ]);
  }

  Widget _mini(String v, String l, Color c, ThemeController t) => Expanded(
          child: Column(children: [
        Text(v,
            style:
                AppTextStyles.numericMedium.copyWith(color: c, fontSize: 20)),
        const SizedBox(height: 2),
        Text(l,
            style:
                AppTextStyles.caption.copyWith(color: t.textSec, fontSize: 10),
            textAlign: TextAlign.center),
      ]));

  Widget _dot(Color color, String label) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(AppRadius.full))),
        const SizedBox(width: 4),
        Text(label, style: AppTextStyles.caption.copyWith(fontSize: 10)),
      ]);

  Widget _chip(String l, ThemeController t) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
          color: t.surfaceVar,
          borderRadius: BorderRadius.circular(AppRadius.full),
          border: Border.all(color: t.border)),
      child: Text(l, style: AppTextStyles.caption.copyWith(color: t.textSec)));
}

/// Consistent stat tile inside the pipeline hero card.
class _PipelineStat extends StatelessWidget {
  final String value;
  final String label;
  final Color color;
  final ThemeController t;
  const _PipelineStat({
    required this.value,
    required this.label,
    required this.color,
    required this.t,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
      decoration: BoxDecoration(
        color: color.withOpacity(0.06),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: color.withOpacity(0.18)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(value,
            style: AppTextStyles.numericMedium.copyWith(
                color: color, fontSize: 20, fontWeight: FontWeight.w700)),
        const SizedBox(height: 2),
        Text(label,
            style:
                AppTextStyles.caption.copyWith(color: t.textSec, fontSize: 10)),
      ]),
    );
  }
}

// ── Recent Onboarding Section ──────────────────────────────────────────────────
// FIX: kept only this version (reads t locally). Removed old version that required this.t.
class _RecentOnboardingSection extends StatelessWidget {
  final DashboardController ctrl;
  const _RecentOnboardingSection({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    final t = ThemeController.to;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: t.surface,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: t.border),
          boxShadow: t.cardShadow),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text('Recent Onboarding',
              style: AppTextStyles.headingSmall.copyWith(color: t.textPrimary)),
          const Spacer(),
          Text('${ctrl.recentOnboarding.length} records',
              style: AppTextStyles.caption.copyWith(color: t.textTert)),
        ]),
        const SizedBox(height: 12),
        ...ctrl.recentOnboarding.map((e) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(children: [
                CircleAvatar(
                    radius: 16,
                    backgroundColor: AppColors.accent.withOpacity(0.12),
                    child: Text(
                        e.name.isNotEmpty ? e.name[0].toUpperCase() : '?',
                        style: AppTextStyles.caption.copyWith(
                            color: AppColors.accent,
                            fontWeight: FontWeight.w700))),
                const SizedBox(width: 10),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(e.name,
                          style: AppTextStyles.bodySmall.copyWith(
                              color: t.textPrimary,
                              fontWeight: FontWeight.w600)),
                      Text('ID: ${e.employeeId}',
                          style: AppTextStyles.caption
                              .copyWith(color: t.textTert, fontSize: 10)),
                    ])),
                StatusBadge(status: e.status),
              ]),
            )),
      ]),
    );
  }
}

// ── Pending Approvals Tile ─────────────────────────────────────────────────────
class _PendingTile extends StatelessWidget {
  final DashboardController ctrl;
  const _PendingTile({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: AppColors.warningLight,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: AppColors.warning.withOpacity(0.3))),
      child: Row(children: [
        const Icon(Icons.hourglass_top_rounded,
            color: AppColors.warning, size: 22),
        const SizedBox(width: 12),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('My Pending Approvals',
              style: AppTextStyles.headingSmall
                  .copyWith(color: AppColors.warning)),
          Text(
              '${ctrl.pendingApprovals.length} hire${ctrl.pendingApprovals.length == 1 ? '' : 's'} awaiting your action',
              style: AppTextStyles.caption),
        ])),
        Text('Review',
            style:
                AppTextStyles.buttonMedium.copyWith(color: AppColors.warning)),
        const SizedBox(width: 4),
        const Icon(Icons.arrow_forward_ios_rounded,
            size: 12, color: AppColors.warning),
      ]),
    );
  }
}
