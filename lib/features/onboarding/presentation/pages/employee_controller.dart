import 'package:get/get.dart';
import 'package:dio/dio.dart';
import '../../../../core/network/api_client.dart';
import 'employee_models.dart';
import '../../data/employee_api.dart';
import '../../domain/employee_models.dart' show EmployeeSummary;

class EmployeeController extends GetxController {
  final employees = <Employee>[].obs;
  final searchQuery = ''.obs;
  final statusFilter = 'ALL'.obs;
  final typeFilter = 'ALL'.obs;
  final isLoading = false.obs;
  final errorMsg = ''.obs;
  final totalRecords = 0.obs;

  // ── Paging ────────────────────────────────────────────────────────────────
  // The app used to request ONE page of 50 and stop, while the header showed
  // the server's totalRecords — so with more than 50 employees the list was
  // silently cut short and never matched the portal. It now pages through.
  static const _pageSize = 50;
  int _page = 0;
  int _totalPages = 1;
  final isLoadingMore = false.obs;

  /// True when the server has more pages than have been loaded. Never true
  /// while the device-side phone fallback is in use (see fetchEmployees).
  bool get hasMore => !_phoneFallback && _page + 1 < _totalPages;
  bool _phoneFallback = false;

  final _api = EmployeeApi();

  @override
  void onInit() {
    super.onInit();
    fetchEmployees();
  }

  /// A new session reusing this permanent instance starts from a clean list
  /// with default filters, not whatever the previous user left behind.
  void resetForNewSession() {
    employees.clear();
    searchQuery.value = '';
    statusFilter.value = 'ALL';
    typeFilter.value = 'ALL';
    errorMsg.value = '';
    totalRecords.value = 0;
    fetchEmployees();
  }

  /// The FilterRequest, built exactly as the portal's buildFilterRequest:
  /// filter fields inside `filters`, empty values left out, sorted by
  /// employeeCode ASC (the portal's default order).
  Map<String, dynamic> _filterRequest(int page, {bool withSearch = true}) {
    final filters = <String, dynamic>{};
    if (statusFilter.value != 'ALL') filters['status'] = statusFilter.value;
    if (typeFilter.value != 'ALL') filters['employmentType'] = typeFilter.value;
    if (withSearch && searchQuery.value.isNotEmpty) {
      filters['search'] = searchQuery.value;
    }
    return {
      'page': page,
      'size': _pageSize,
      'sortBy': 'employeeCode',
      'sortDir': 'ASC',
      'filters': filters,
    };
  }

  // Typed (not `dynamic`) so any field mismatch is a compile error in the
  // editor, never a NoSuchMethodError at runtime. Uses only fields that
  // EmployeeSummary has always had, so it works with your existing
  // domain/employee_models.dart unchanged.
  static Employee _toEmployee(EmployeeSummary s) => Employee(
        id: s.id,
        employeeCode: s.employeeCode,
        firstName: s.firstName,
        lastName: s.lastName,
        email: s.email,
        phone: s.phone,
        status: s.status,
        // Was `?? 'CONTRACT'`: an employee with no type on record was shown
        // as Contractual, and the old device-side type filter then counted
        // them as one. Show what the server sent; the card hides an empty one.
        employmentType: s.employmentType ?? '',
        designation: s.designation,
        department: s.department,
        branch: s.branch,
        profilePhotoUrl: s.profilePhotoUrl,
      );

  Future<void> fetchEmployees({int page = 0}) async {
    isLoading.value = true;
    errorMsg.value = '';
    _phoneFallback = false;
    try {
      final res = await _api.getEmployees(_filterRequest(0));

      _page = 0;
      _totalPages = res.totalPages ?? 1;
      employees.value = (res.data ?? []).map(_toEmployee).toList();
      totalRecords.value = res.totalRecords ?? employees.length;

      // ── Mobile-number search fallback ──────────────────────────────────
      // If the search box holds a number and the server's search returned
      // nothing, load the same list WITHOUT the search term (same endpoint,
      // same request otherwise) and let `filtered` match the phone number
      // on the device.
      if (employees.isEmpty && _isNumberQuery(searchQuery.value)) {
        final all =
            await _api.getEmployees(_filterRequest(0, withSearch: false));
        _phoneFallback = true;
        employees.value = (all.data ?? []).map(_toEmployee).toList();
        // Show the number of matches, not the size of the whole list.
        totalRecords.value = filtered.length;
      }
    } on DioException catch (e) {
      errorMsg.value = ApiFailure.fromDioException(e).message;
    } catch (e) {
      errorMsg.value = 'Failed to load employees: $e';
    } finally {
      isLoading.value = false;
    }
  }

  /// Next page, appended. Called by the list when it nears the end.
  Future<void> loadMore() async {
    if (!hasMore || isLoading.value || isLoadingMore.value) return;
    isLoadingMore.value = true;
    try {
      final next = _page + 1;
      final res = await _api.getEmployees(_filterRequest(next));
      _page = next;
      _totalPages = res.totalPages ?? _totalPages;
      employees.addAll((res.data ?? []).map(_toEmployee));
      if (res.totalRecords != null) totalRecords.value = res.totalRecords!;
    } on DioException catch (e) {
      // Keep what is loaded; the next scroll retries.
      errorMsg.value = ApiFailure.fromDioException(e).message;
    } catch (_) {
    } finally {
      isLoadingMore.value = false;
    }
  }

  /// What the list shows.
  ///
  /// The server has ALREADY applied status, type and search — this used to
  /// apply all three again on the device, which made rows disappear:
  ///  • status: the backend treats ACTIVE / INACTIVE / DEPLOYED / UNASSIGNED
  ///    as GROUPS (INACTIVE = terminated, resigned or absconding). Re-checking
  ///    `e.status == 'INACTIVE'` dropped every row the server correctly sent.
  ///  • search: the server matches fields the device can't see (email and
  ///    more); re-checking name/code/branch/phone dropped those matches.
  /// So the server's answer is shown as-is, exactly like the portal. The one
  /// exception is the phone fallback, where the search term was deliberately
  /// NOT sent and the device does the matching itself.
  List<Employee> get filtered {
    if (!_phoneFallback) return employees;
    final q = searchQuery.value.toLowerCase();
    return employees.where((e) => _phoneMatches(e, q)).toList();
  }

  /// True when the search text is a number — digits, with optional
  /// spaces, '+' or '-' (e.g. "9876543210", "98765 43210", "+91 98765...").
  static bool _isNumberQuery(String q) {
    final t = q.trim();
    return t.isNotEmpty &&
        RegExp(r'^[\d\s+\-]+$').hasMatch(t) &&
        t.replaceAll(RegExp(r'\D'), '').isNotEmpty;
  }

  /// Mobile-number match on digits only, so spaces / dashes don't matter
  /// and a pasted "+91 9876543210" still finds 9876543210.
  static bool _phoneMatches(Employee e, String q) {
    if (!_isNumberQuery(q)) return false;
    var digits = q.replaceAll(RegExp(r'\D'), '');
    if (digits.length == 12 && digits.startsWith('91')) {
      digits = digits.substring(2); // drop +91 country code
    }
    final String? phone = e.phone;
    final phoneDigits = (phone ?? '').replaceAll(RegExp(r'\D'), '');
    return phoneDigits.isNotEmpty && phoneDigits.contains(digits);
  }

  void applyFilters() => fetchEmployees();

  void updateEmployee(Employee updated) {
    final idx = employees.indexWhere((e) => e.id == updated.id);
    if (idx != -1) employees[idx] = updated;
  }

  Employee? findById(int id) {
    try {
      return employees.firstWhere((e) => e.id == id);
    } catch (_) {
      return null;
    }
  }
}
