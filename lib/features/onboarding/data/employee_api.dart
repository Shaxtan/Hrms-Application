import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import '../../../core/network/api_client.dart';
import '../domain/employee_models.dart';

class EmployeeApi {
  final Dio _dio = ApiClient.instance;

  // ── Employee list ─────────────────────────────────────────────────────────
  Future<ApiResponse<List<EmployeeSummary>>> getEmployees(
    Map<String, dynamic> filterRequest,
  ) async {
    final res = await _dio.post('/api/v1/employees/list', data: filterRequest);
    final json = res.data as Map<String, dynamic>;
    final list = (json['data'] as List?)
            ?.map((e) => EmployeeSummary.fromJson(e))
            .toList() ??
        [];
    return ApiResponse<List<EmployeeSummary>>(
      data: list,
      message: json['message'],
      totalRecords: json['totalRecords'],
      page: json['page'],
      totalPages: json['totalPages'],
    );
  }

  // ── Create employee (provisional) ────────────────────────────────────────
  Future<Map<String, dynamic>> createEmployee(
    Map<String, dynamic> payload,
  ) async {
    final res = await _dio.post('/api/v1/employees', data: payload);
    return res.data as Map<String, dynamic>;
  }

  // ── Finalize employee creation ────────────────────────────────────────────
  Future<Map<String, dynamic>> finalizeEmployeeCreation(
    int employeeId,
  ) async {
    final res =
        await _dio.post('/api/v1/employees/$employeeId/finalize-creation');
    return res.data as Map<String, dynamic>;
  }

  // ── Discard provisional employee ─────────────────────────────────────────
  Future<void> discardEmployeeCreation(int employeeId) async {
    await _dio.post('/api/v1/employees/$employeeId/discard-creation');
  }

  // ── Finalize, repeated on no answer (BRD §4.1 / ADR-082) ──────────────────
  /// Finish is safe to repeat — the server never makes anything twice. So on
  /// NO answer (timeout / no network) or a 5xx it is called again, at most 2
  /// more times, after 1 s and then 3 s. A 4xx is a real answer and is thrown
  /// straight away. Returns the whole response body, like
  /// [finalizeEmployeeCreation].
  Future<Map<String, dynamic>> finalizeEmployeeCreationWithRetry(
    int employeeId,
  ) async {
    const waits = [Duration(seconds: 1), Duration(seconds: 3)];
    for (var attempt = 0;; attempt++) {
      try {
        return await finalizeEmployeeCreation(employeeId);
      } on DioException catch (e) {
        final code = e.response?.statusCode;
        final retryable = e.response == null || (code != null && code >= 500);
        if (!retryable || attempt >= waits.length) rethrow;
        await Future.delayed(waits[attempt]);
      }
    }
  }

  // ── Upload profile photo ──────────────────────────────────────────────────
  Future<Map<String, dynamic>> uploadProfilePicture(
    int employeeId,
    File file,
  ) async {
    final bytes = await file.readAsBytes();
    final fileName = file.path.split('/').last.split('\\').last;
    final formData = FormData.fromMap({
      'photo': MultipartFile.fromBytes(
        bytes,
        filename: fileName.isNotEmpty ? fileName : 'photo.jpg',
      ),
    });
    final res = await _dio.post(
      '/api/v1/employees/$employeeId/photo',
      data: formData,
    );
    return res.data as Map<String, dynamic>;
  }

  // ── Upload profile photo from bytes ───────────────────────────────────────
  // POST /api/v1/employees/{id}/photo — part "photo" (the portal's
  // uploadProfilePicture). Takes the cropped image's bytes, so it works on the
  // web build too (no dart:io File). Used by My Profile → Edit Profile.
  Future<Map<String, dynamic>> uploadProfilePhotoBytes(
    int employeeId,
    Uint8List bytes, {
    String filename = 'photo.png',
    String mimeType = 'image/png',
  }) async {
    final type = mimeType.split('/');
    final formData = FormData.fromMap({
      'photo': MultipartFile.fromBytes(
        bytes,
        filename: filename,
        contentType: DioMediaType(type.first, type.last),
      ),
    });
    final res = await _dio.post(
      '/api/v1/employees/$employeeId/photo',
      data: formData,
    );
    return res.data is Map<String, dynamic>
        ? res.data as Map<String, dynamic>
        : <String, dynamic>{};
  }

  // ── Add bank account ──────────────────────────────────────────────────────
  Future<Map<String, dynamic>> addBankAccount(
    int employeeId,
    Map<String, dynamic> payload,
  ) async {
    final res = await _dio.post(
      '/api/v1/employees/$employeeId/bank-accounts',
      data: payload,
    );
    return res.data as Map<String, dynamic>;
  }

  // ── Add family member ─────────────────────────────────────────────────────
  Future<Map<String, dynamic>> addFamilyMember(
    int employeeId,
    Map<String, dynamic> payload,
  ) async {
    final res = await _dio.post(
      '/api/v1/employees/$employeeId/family-members',
      data: payload,
    );
    return res.data as Map<String, dynamic>;
  }

  // ── Add emergency contact ─────────────────────────────────────────────────
  Future<Map<String, dynamic>> addEmergencyContact(
    int employeeId,
    Map<String, dynamic> payload,
  ) async {
    final res = await _dio.post(
      '/api/v1/employees/$employeeId/emergency-contacts',
      data: payload,
    );
    return res.data as Map<String, dynamic>;
  }

  // ── Aadhaar dedup check ───────────────────────────────────────────────────
  /// [creationAttemptKey] — the Add Employee form's attempt key. With it the
  /// server never reports the form's OWN unfinished draft as a duplicate.
  /// Optional, so every existing caller keeps working unchanged.
  Future<Map<String, dynamic>> checkAadhaar(String aadhaarNumber,
      {String? creationAttemptKey}) async {
    final res = await _dio.post(
      '/api/v1/employees/check-aadhaar',
      data: {
        'aadhaarNumber': aadhaarNumber,
        if (creationAttemptKey != null)
          'creationAttemptKey': creationAttemptKey,
      },
    );
    return res.data as Map<String, dynamic>;
  }

  // ── Availability check (email / phone / PAN / code) ───────────────────────
  Future<Map<String, dynamic>> checkAvailability(
    Map<String, dynamic> payload,
  ) async {
    final res = await _dio.post(
      '/api/v1/employees/check-availability',
      data: payload,
    );
    return res.data as Map<String, dynamic>;
  }

  // ── My submissions (supervisor) ───────────────────────────────────────────
  Future<List<dynamic>> getMySubmissions() async {
    final res = await _dio.get('/api/v1/employees/my-submissions');
    final data = res.data;
    return (data['data'] as List?) ?? [];
  }

  // ── Pending onboarding (approver) ─────────────────────────────────────────
  Future<List<dynamic>> getPendingOnboarding() async {
    final res = await _dio.get('/api/v1/employees/onboarding/pending');
    final data = res.data;
    return (data['data'] as List?) ?? [];
  }

  // ── Upload document ───────────────────────────────────────────────────────
  Future<Map<String, dynamic>> uploadDocument({
    required int employeeId,
    required String documentCategory,
    required String documentType,
    required File file,
    bool replaceExisting = true,
  }) async {
    final bytes = await file.readAsBytes();
    final fileName = file.path.split('/').last.split('\\').last;
    final formData = FormData.fromMap({
      'file': MultipartFile.fromBytes(
        bytes,
        filename: fileName.isNotEmpty ? fileName : 'document.jpg',
      ),
      'employeeId': employeeId.toString(),
      'documentCategory': documentCategory,
      'documentType': documentType,
      'replaceExisting': replaceExisting.toString(),
    });
    final res = await _dio.post('/api/v1/documents/upload', data: formData);
    return res.data as Map<String, dynamic>;
  }

  // ── Dashboard summary ─────────────────────────────────────────────────────
  Future<Map<String, dynamic>> getDashboardSummary() async {
    final res = await _dio.get('/api/v1/dashboard/summary');
    return res.data as Map<String, dynamic>;
  }

  // ── Get single employee by ID ────────────────────────────────────────────
  Future<Map<String, dynamic>> getEmployeeById(int id) async {
    final res = await _dio.get('/api/v1/employees/$id');
    return res.data as Map<String, dynamic>;
  }

  // ── My own profile ───────────────────────────────────────────────────────
  // GET /api/v1/employees/me — the JWT says whose record (the portal's
  // getMyProfile). Returns the record itself (the response's `data`), with
  // profilePhotoUrl, phone, currentAddress, bloodGroup, aadhaarLast4, …
  // Throws on 404 when the login has no employee record.
  Future<Map<String, dynamic>> getMyProfile() async {
    final res = await _dio.get('/api/v1/employees/me');
    final data = res.data is Map ? res.data['data'] : null;
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  // ── Patch (update) employee ──────────────────────────────────────────────
  Future<Map<String, dynamic>> patchEmployee(
    int employeeId,
    Map<String, dynamic> payload,
  ) async {
    final res = await _dio.patch(
      '/api/v1/employees/$employeeId',
      data: payload,
    );
    return res.data as Map<String, dynamic>;
  }

  // ── Get employee documents ───────────────────────────────────────────────
  Future<List<dynamic>> getEmployeeDocuments(int employeeId) async {
    final res = await _dio.post('/api/v1/documents/list', data: {
      'page': 0,
      'size': 50,
      'sortBy': 'createdAt',
      'sortDir': 'DESC',
      'filters': {'employeeId': employeeId},
    });
    return (res.data?['data'] as List?) ?? [];
  }

  // ── Get family members ───────────────────────────────────────────────────
  Future<List<dynamic>> getFamilyMembers(int employeeId) async {
    final res = await _dio.get('/api/v1/employees/$employeeId/family-members');
    return (res.data?['data'] as List?) ?? [];
  }

  // ── Get emergency contacts ───────────────────────────────────────────────
  Future<List<dynamic>> getEmergencyContacts(int employeeId) async {
    final res =
        await _dio.get('/api/v1/employees/$employeeId/emergency-contacts');
    return (res.data?['data'] as List?) ?? [];
  }

  // ── Get bank accounts ────────────────────────────────────────────────────
  Future<List<dynamic>> getBankAccounts(int employeeId) async {
    final res = await _dio.get('/api/v1/employees/$employeeId/bank-accounts');
    return (res.data?['data'] as List?) ?? [];
  }

  // ── Build authenticated photo URL ────────────────────────────────────────
  static String buildPhotoUrl(String? profilePhotoUrl, int employeeId) {
    if (profilePhotoUrl != null && profilePhotoUrl.isNotEmpty) {
      if (profilePhotoUrl.startsWith('http')) return profilePhotoUrl;
      // Relative URL — prepend the core service base
      return 'http://103.139.58.189:8081$profilePhotoUrl';
    }
    return 'http://103.139.58.189:8081/api/v1/employees/$employeeId/photo';
  }

  // ── Client companies ──────────────────────────────────────────────────────
  Future<List<ClientCompany>> getClientCompanies() async {
    final res = await _dio.post(
      '/api/v1/client-companies/list',
      data: {'page': 0, 'size': 100},
    );
    final data = res.data['data'];
    final list = (data is List ? data : data['content'] as List? ?? []);
    return list.map((e) => ClientCompany.fromJson(e)).toList();
  }

  // ── Branches ──────────────────────────────────────────────────────────────
  Future<List<Branch>> getBranches() async {
    final res = await _dio.get(
      '/api/v1/branches',
      queryParameters: {'activeOnly': true},
    );
    return ((res.data['data'] as List?) ?? [])
        .map((e) => Branch.fromJson(e))
        .toList();
  }

  // ── Effective departments for a branch ────────────────────────────────────
  Future<List<Department>> getEffectiveDepartments(int branchId) async {
    final res =
        await _dio.get('/api/v1/branches/$branchId/effective-departments');
    return ((res.data['data'] as List?) ?? [])
        .map((e) => Department.fromJson(e))
        .toList();
  }

  // ── Departments ───────────────────────────────────────────────────────────
  Future<List<Department>> getDepartments() async {
    final res = await _dio.post(
      '/api/v1/departments/list',
      data: {
        'page': 0,
        'size': 200,
        'sortBy': 'departmentName',
        'sortDir': 'ASC',
        'filters': {}
      },
    );
    final data = res.data['data'];
    final list = (data is List ? data : data['content'] as List? ?? []);
    return list.map((e) => Department.fromJson(e)).toList();
  }

  // ── Designations ──────────────────────────────────────────────────────────
  Future<List<Designation>> getDesignations() async {
    final res = await _dio.post(
      '/api/v1/designations/list',
      data: {
        'page': 0,
        'size': 200,
        'sortBy': 'designationName',
        'sortDir': 'ASC',
        'filters': {}
      },
    );
    final data = res.data['data'];
    final list = (data is List ? data : data['content'] as List? ?? []);
    return list.map((e) => Designation.fromJson(e)).toList();
  }

  // ── Approve / Reject ──────────────────────────────────────────────────────
  /// POST /api/v1/employees/{id}/approve
  ///
  /// Scope-driven approval: acts directly on the employee record, gated
  /// server-side on `approval.act` + branch/client scope + segregation of
  /// duties. Approval does NOT activate — it lands the hire in
  /// PENDING_SALARY_SETUP.
  ///
  /// [overrides] mirrors the web portal exactly: every field is optional and
  /// the endpoint binds the body as required=false, so an untouched approval
  /// posts `{}` and keeps everything the supervisor captured. Recognised keys:
  ///   joiningDate, branchId, clientCompanyId, departmentId, expectedVersion.
  ///
  /// Returns the response `data` so the caller can read the employeeCode the
  /// approval issued. Throws on 409 when the hire changed since it was read.
  Future<Map<String, dynamic>> approveOnboarding(int id,
      [Map<String, dynamic>? overrides]) async {
    final res = await _dio.post('/api/v1/employees/$id/approve',
        data: overrides ?? <String, dynamic>{});
    return (res.data?['data'] as Map<String, dynamic>?) ?? {};
  }

  /// Same call as [approveOnboarding], but returns the WHOLE answer so the
  /// caller can show the server's `message` too:
  ///   "Onboarding approved." | "Approved — but the login could not be
  ///   created…" | "…no access role could be given…" | both.
  /// The approval itself always stands — never retry it.
  Future<Map<String, dynamic>> approveOnboardingWithMessage(int id,
      [Map<String, dynamic>? overrides]) async {
    final res = await _dio.post('/api/v1/employees/$id/approve',
        data: overrides ?? <String, dynamic>{});
    return (res.data as Map<String, dynamic>?) ?? {};
  }

  Future<void> rejectOnboarding(int id, String? reason) async {
    await _dio.post('/api/v1/employees/$id/reject', data: {'reason': reason});
  }

  // ── Bootstrap (RBAC) — permissions + dataScope + menu ────────────────────
  // GET /api/v1/me/bootstrap — mirrors the web fetchAndStoreBootstrap
  // Returns: { permissions: [...], roles: [...], dataScope: {...}, ... }
  Future<Map<String, dynamic>> getBootstrap() async {
    final res = await _dio.get('/api/v1/me/bootstrap');
    return (res.data?['data'] as Map<String, dynamic>?) ?? {};
  }

  // ── Attendance ledger (My Attendance month grid) ──────────────────────────
  // GET /api/v1/attendance/ledger?employeeId&from&to
  // Returns one entry PER CALENDAR DAY in the range:
  //   { date, recorded, day: {...}|null, derivedStatus, anomalies: [] }
  // `day` is the full attendance record when recorded == true; otherwise
  // `derivedStatus` carries NO_RECORD / WEEK_OFF / FUTURE / HOLIDAY etc.
  Future<List<dynamic>> getAttendanceLedger({
    required int employeeId,
    required String from,
    required String to,
  }) async {
    final res = await _dio.get('/api/v1/attendance/ledger', queryParameters: {
      'employeeId': employeeId,
      'from': from,
      'to': to,
    });
    return (res.data?['data'] as List?) ?? [];
  }

  // ── Monthly attendance summary ────────────────────────────────────────────
  // GET /api/v1/attendance/{employeeId}/monthly-summary?month&year
  // Returns: { totalWorkingDays, presentDays, absentDays, halfDays, lateDays,
  //            leavesTaken, overtimeHours, paidDays, payableDays, lopDays, … }
  Future<Map<String, dynamic>> getMonthlySummary(
    int employeeId,
    int month,
    int year,
  ) async {
    final res = await _dio.get(
      '/api/v1/attendance/$employeeId/monthly-summary',
      queryParameters: {'month': month, 'year': year},
    );
    return (res.data?['data'] as Map<String, dynamic>?) ?? {};
  }

  // ── IFSC lookup ───────────────────────────────────────────────────────────
  // GET /api/v1/verifications/ifsc/{ifsc}
  // Returns bank + branch details for a valid IFSC:
  //   { ifsc, bankCode, bankName, branchName, address, city, district, state,
  //     phone, micr, swift, paymentModes: {...}, source, retrievedAt }
  // NOTE: this verifies the IFSC only — never the account itself.
  // Throws on 404 when the IFSC isn't in the directory.
  Future<Map<String, dynamic>> verifyIfsc(String ifsc) async {
    final res = await _dio.get('/api/v1/verifications/ifsc/$ifsc');
    return (res.data?['data'] as Map<String, dynamic>?) ?? {};
  }
}
