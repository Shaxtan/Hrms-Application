import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shimmer/shimmer.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/shared_widgets.dart';
import '../../../../shared/widgets/auth_image.dart';
import '../../data/employee_api.dart';
import 'employee_controller.dart';
import 'employee_models.dart';
import 'employee_edit_page.dart';

class EmployeeListPage extends StatelessWidget {
  const EmployeeListPage({super.key});

  @override
  Widget build(BuildContext context) {
    final ctrl = Get.find<EmployeeController>();
    return Obx(() {
      final t = ThemeController.to;
      return Scaffold(
        backgroundColor: t.bg,
        appBar: SharedAppBar(
          title: 'Employees',
          subtitle: '${ctrl.totalRecords.value} records',
          extraActions: [
            IconButton(
              icon: Icon(Icons.refresh_rounded, color: t.textSec, size: 20),
              onPressed: () => ctrl.fetchEmployees(),
            ),
          ],
        ),
        body: Column(children: [
          _SearchBar(ctrl: ctrl, t: t),
          Expanded(child: _EmployeeList(ctrl: ctrl, t: t)),
        ]),
      );
    });
  }
}

class _SearchBar extends StatelessWidget {
  final EmployeeController ctrl;
  final ThemeController t;
  const _SearchBar({required this.ctrl, required this.t});

  @override
  Widget build(BuildContext context) {
    return Container(
      color: t.surface,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(children: [
        TextField(
          onChanged: (v) {
            ctrl.searchQuery.value = v;
            // Debounce: re-fetch from server after typing stops
            Future.delayed(const Duration(milliseconds: 400), () {
              if (ctrl.searchQuery.value == v) ctrl.fetchEmployees();
            });
          },
          style: AppTextStyles.bodyMedium.copyWith(color: t.textPrimary),
          decoration: InputDecoration(
            hintText: 'Search name, code, mobile, branch…',
            hintStyle: AppTextStyles.bodyMedium.copyWith(color: t.textTert),
            prefixIcon: Icon(Icons.search_rounded, color: t.textTert, size: 20),
            filled: true,
            fillColor: t.surfaceVar,
            contentPadding: const EdgeInsets.symmetric(vertical: 10),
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
          ),
        ),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            _Chip(ctrl: ctrl, t: t, type: 'status', value: 'ALL', label: 'All'),
            _Chip(
                ctrl: ctrl,
                t: t,
                type: 'status',
                value: 'ACTIVE',
                label: 'Active',
                color: AppColors.success),
            // The portal's full status set (EmployeeFilters STATUS_OPTIONS).
            // DEPLOYED / UNASSIGNED / INACTIVE are groups the server resolves,
            // not stored statuses — e.g. INACTIVE is terminated, resigned or
            // absconding — so they only work because nothing on the device
            // re-filters the rows any more.
            _Chip(
                ctrl: ctrl,
                t: t,
                type: 'status',
                value: 'DEPLOYED',
                label: 'Deployed',
                color: AppColors.success),
            _Chip(
                ctrl: ctrl,
                t: t,
                type: 'status',
                value: 'UNASSIGNED',
                label: 'Unassigned',
                color: AppColors.warning),
            _Chip(
                ctrl: ctrl,
                t: t,
                type: 'status',
                value: 'PENDING_APPROVAL',
                label: 'Pending',
                color: AppColors.warning),
            _Chip(
                ctrl: ctrl,
                t: t,
                type: 'status',
                value: 'PENDING_SALARY_SETUP',
                label: 'Salary Setup',
                color: AppColors.info),
            _Chip(
                ctrl: ctrl,
                t: t,
                type: 'status',
                value: 'REJECTED',
                label: 'Rejected',
                color: AppColors.danger),
            _Chip(
                ctrl: ctrl,
                t: t,
                type: 'status',
                value: 'INACTIVE',
                label: 'Inactive',
                color: AppColors.danger),
            const SizedBox(width: 12),
            Container(width: 1, height: 20, color: t.border),
            const SizedBox(width: 12),
            _Chip(
                ctrl: ctrl,
                t: t,
                type: 'type',
                value: 'ALL',
                label: 'All Types'),
            _Chip(
                ctrl: ctrl,
                t: t,
                type: 'type',
                value: 'FULL_TIME',
                label: 'Staff',
                color: AppColors.success),
            _Chip(
                ctrl: ctrl,
                t: t,
                type: 'type',
                value: 'CONTRACT',
                label: 'Contract',
                color: AppColors.accent),
            _Chip(
                ctrl: ctrl,
                t: t,
                type: 'type',
                value: 'NAPS',
                label: 'NAPS',
                color: AppColors.info),
            _Chip(
                ctrl: ctrl,
                t: t,
                type: 'type',
                value: 'INTERN',
                label: 'Intern',
                color: AppColors.warning),
          ]),
        ),
      ]),
    );
  }
}

class _Chip extends StatelessWidget {
  final EmployeeController ctrl;
  final ThemeController t;
  final String type, value, label;
  final Color? color;
  const _Chip(
      {required this.ctrl,
      required this.t,
      required this.type,
      required this.value,
      required this.label,
      this.color});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final sel = type == 'status'
          ? ctrl.statusFilter.value == value
          : ctrl.typeFilter.value == value;
      final activeColor = color ?? AppColors.accent;
      return GestureDetector(
        onTap: () {
          if (type == 'status')
            ctrl.statusFilter.value = value;
          else
            ctrl.typeFilter.value = value;
          ctrl.fetchEmployees(); // Re-fetch with new filter
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          margin: const EdgeInsets.only(right: 8),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: sel ? activeColor.withOpacity(0.12) : t.surfaceVar,
            borderRadius: BorderRadius.circular(AppRadius.full),
            border: Border.all(
                color: sel ? activeColor : t.border, width: sel ? 1.5 : 1),
          ),
          child: Text(label,
              style: AppTextStyles.caption.copyWith(
                  color: sel ? activeColor : t.textSec,
                  fontWeight: sel ? FontWeight.w600 : FontWeight.w400)),
        ),
      );
    });
  }
}

class _EmployeeList extends StatelessWidget {
  final EmployeeController ctrl;
  final ThemeController t;
  const _EmployeeList({required this.ctrl, required this.t});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      if (ctrl.isLoading.value && ctrl.employees.isEmpty) {
        // Shimmer skeleton rows shaped like real cards — communicates layout
        // while loading instead of a bare spinner.
        return Shimmer.fromColors(
          baseColor: t.surface,
          highlightColor: t.surfaceVar,
          child: ListView.separated(
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            itemCount: 8,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (_, __) => Container(
              height: 84,
              decoration: BoxDecoration(
                  color: t.surface,
                  borderRadius: BorderRadius.circular(AppRadius.lg)),
            ),
          ),
        );
      }
      if (ctrl.errorMsg.value.isNotEmpty && ctrl.employees.isEmpty) {
        return Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.error_outline_rounded,
              color: AppColors.danger, size: 48),
          const SizedBox(height: 12),
          Text(ctrl.errorMsg.value,
              style: AppTextStyles.bodySmall.copyWith(color: t.textSec),
              textAlign: TextAlign.center),
          const SizedBox(height: 12),
          ElevatedButton(
              onPressed: () => ctrl.fetchEmployees(),
              child: const Text('Retry')),
        ]));
      }
      final items = ctrl.filtered;
      if (items.isEmpty) {
        return Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.people_outline_rounded, color: t.textTert, size: 52),
          const SizedBox(height: 12),
          Text('No employees found',
              style: AppTextStyles.headingSmall.copyWith(color: t.textPrimary)),
          const SizedBox(height: 6),
          Text('Try adjusting your search or filters',
              style: AppTextStyles.bodySmall.copyWith(color: t.textSec)),
        ]));
      }
      return RefreshIndicator(
        onRefresh: () => ctrl.fetchEmployees(),
        child: ListView.separated(
          padding: const EdgeInsets.all(16),
          // One extra row at the end while more pages exist on the server.
          itemCount: items.length + (ctrl.hasMore ? 1 : 0),
          separatorBuilder: (_, __) => const SizedBox(height: 10),
          itemBuilder: (_, i) {
            if (i >= items.length) {
              // Reaching the end asks for the next page — the list used to
              // stop at the first 50 while the header showed the real total.
              WidgetsBinding.instance
                  .addPostFrameCallback((_) => ctrl.loadMore());
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(
                    child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2))),
              );
            }
            return _EmployeeCard(emp: items[i], t: t);
          },
        ),
      );
    });
  }
}

class _EmployeeCard extends StatelessWidget {
  final Employee emp;
  final ThemeController t;
  const _EmployeeCard({required this.emp, required this.t});

  static const _typeMap = <String, (Color, Color, String)>{
    'CONTRACT': (AppColors.accentLight, AppColors.accent, 'Contractual'),
    'NAPS': (AppColors.infoLight, AppColors.info, 'NAPS'),
    'FULL_TIME': (AppColors.successLight, AppColors.success, 'Staff'),
    'INTERN': (AppColors.warningLight, AppColors.warning, 'Intern'),
  };

  @override
  Widget build(BuildContext context) {
    final tc = _typeMap[emp.employmentType] ??
        (t.surfaceVar, t.textSec, emp.employmentType);
    return Container(
      decoration: BoxDecoration(
          color: t.surface,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: t.border),
          boxShadow: t.cardShadow),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          onTap: () => Get.to(() => EmployeeEditPage(employeeId: emp.id),
              transition: Transition.cupertino),
          child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(children: [
                _EmployeeAvatar(emp: emp, size: 48),
                const SizedBox(width: 12),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Row(children: [
                        Expanded(
                            child: Text(emp.fullName,
                                style: AppTextStyles.bodyMedium.copyWith(
                                    fontWeight: FontWeight.w600,
                                    color: t.textPrimary))),
                        StatusBadge(status: emp.status),
                      ]),
                      const SizedBox(height: 4),
                      Text(emp.employeeCode,
                          style: AppTextStyles.caption.copyWith(
                              color: t.textTert, fontFamily: 'monospace')),
                      const SizedBox(height: 6),
                      Row(children: [
                        if (emp.designation != null &&
                            emp.designation!.isNotEmpty) ...[
                          Icon(Icons.work_outline_rounded,
                              size: 11, color: t.textTert),
                          const SizedBox(width: 3),
                          Flexible(
                              child: Text(emp.designation!,
                                  style: AppTextStyles.caption
                                      .copyWith(color: t.textSec, fontSize: 11),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis)),
                          const SizedBox(width: 8),
                        ],
                        if (emp.employmentType.isNotEmpty)
                          Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                  color: tc.$1,
                                  borderRadius:
                                      BorderRadius.circular(AppRadius.full)),
                              child: Text(tc.$3,
                                  style: AppTextStyles.caption.copyWith(
                                      color: tc.$2,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600))),
                      ]),
                      if (emp.branch != null) ...[
                        const SizedBox(height: 4),
                        Row(children: [
                          Icon(Icons.location_on_outlined,
                              size: 11, color: t.textTert),
                          const SizedBox(width: 3),
                          Text(
                              '${emp.branch}${emp.client != null ? ' · ${emp.client}' : ''}',
                              style: AppTextStyles.caption
                                  .copyWith(color: t.textTert, fontSize: 11)),
                        ]),
                      ],
                    ])),
                const SizedBox(width: 8),
                Icon(Icons.chevron_right_rounded, color: t.textTert, size: 18),
              ])),
        ),
      ),
    );
  }
}

// ── Reusable avatar that shows photo or initials fallback ──────────────────
class _EmployeeAvatar extends StatelessWidget {
  final Employee emp;
  final double size;
  const _EmployeeAvatar({required this.emp, this.size = 48});

  @override
  Widget build(BuildContext context) {
    final hasPhoto =
        emp.profilePhotoUrl != null && emp.profilePhotoUrl!.isNotEmpty;
    // Use the API path (relative) so Dio's interceptor adds auth headers
    final photoPath =
        hasPhoto ? emp.profilePhotoUrl! : '/api/v1/employees/${emp.id}/photo';

    return Container(
      width: size,
      height: size,
      clipBehavior: Clip.antiAlias,
      decoration:
          BoxDecoration(borderRadius: BorderRadius.circular(size * 0.3)),
      child: AuthImage(
        url: photoPath,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorWidget: _initialsWidget(),
      ),
    );
  }

  Widget _initialsWidget() => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
              colors: [Color(0xFF4F46E5), Color(0xFF7C3AED)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight),
          borderRadius: BorderRadius.circular(size * 0.3),
        ),
        child: Center(
            child: Text(emp.initials,
                style: AppTextStyles.headingSmall
                    .copyWith(color: Colors.white, fontSize: size * 0.28))),
      );
}
