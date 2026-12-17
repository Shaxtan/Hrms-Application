import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import '../../../core/network/api_client.dart';

// ═══════════════════════════════════════════════════════════════════════════════
// SELF-SERVICE API — the calls the portal's My Profile, Active Sessions and
// Notifications use, one for one (api/employeeApi.js, documentApi.js,
// payrollApi.js, leaveApi.js, attendanceApi.js, authApi.js, notificationApi.js).
//
// Every path goes through ApiClient, which routes it to the right module and
// adds your token (and seals / opens encrypted bodies when that is on).
// ═══════════════════════════════════════════════════════════════════════════════

/// A page of a list answer: { data: [...], page, totalRecords, totalPages }.
class PagedList {
  final List<Map<String, dynamic>> rows;
  final int page;
  final int totalRecords;
  final int totalPages;
  const PagedList(this.rows, this.page, this.totalRecords, this.totalPages);
}

class SelfServiceApi {
  final Dio _dio = ApiClient.instance;

  // ── helpers ───────────────────────────────────────────────────────────────
  static dynamic _data(Response res) {
    final body = res.data;
    return body is Map ? body['data'] : null;
  }

  static List<Map<String, dynamic>> _rows(dynamic v) {
    if (v is List) {
      return v
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    return <Map<String, dynamic>>[];
  }

  static Map<String, dynamic> _map(dynamic v) =>
      v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

  static int _int(dynamic v) =>
      v is int ? v : int.tryParse(v?.toString() ?? '') ?? 0;

  static PagedList _paged(Response res) {
    final body = res.data is Map ? res.data as Map : const {};
    return PagedList(
      _rows(body['data']),
      _int(body['page']),
      _int(body['totalRecords']),
      _int(body['totalPages']),
    );
  }

  static Options get _bytes => Options(responseType: ResponseType.bytes);

  /// The server's own message for a failed call — also when the answer was
  /// asked for as bytes (a PDF), where the error body arrives as bytes too.
  static String? errorMessage(Object e) {
    if (e is! DioException) return null;
    dynamic d = e.response?.data;
    if (d is List<int>) {
      try {
        d = jsonDecode(utf8.decode(d));
      } catch (_) {
        return null;
      }
    }
    if (d is Map) {
      final m = d['message']?.toString();
      if (m != null && m.trim().isNotEmpty) return m;
    }
    return null;
  }

  // ── Aadhaar reveal (audited) ──────────────────────────────────────────────
  // GET /api/v1/employees/{id}/identity/aadhaar → data.aadhaar
  Future<String?> revealAadhaar(int employeeId) async {
    final res =
        await _dio.get('/api/v1/employees/$employeeId/identity/aadhaar');
    final d = _data(res);
    final a = d is Map ? d['aadhaar']?.toString() : null;
    return (a == null || a.trim().isEmpty) ? null : a;
  }

  // ── ID card PDF ───────────────────────────────────────────────────────────
  // GET /api/v1/employees/{id}/id-card (application/pdf)
  Future<Uint8List> downloadIdCard(int employeeId) async {
    final res = await _dio.get('/api/v1/employees/$employeeId/id-card',
        options: _bytes);
    return Uint8List.fromList(res.data as List<int>);
  }

  // ── Bank accounts ─────────────────────────────────────────────────────────
  Future<List<Map<String, dynamic>>> listBankAccounts(int employeeId) async {
    final res = await _dio.get('/api/v1/employees/$employeeId/bank-accounts');
    return _rows(_data(res));
  }

  Future<Map<String, dynamic>> addBankAccount(
      int employeeId, Map<String, dynamic> payload) async {
    final res = await _dio.post('/api/v1/employees/$employeeId/bank-accounts',
        data: payload);
    return _map(_data(res));
  }

  Future<Map<String, dynamic>> updateBankAccount(
      int employeeId, int accountId, Map<String, dynamic> payload) async {
    final res = await _dio.put(
        '/api/v1/employees/$employeeId/bank-accounts/$accountId',
        data: payload);
    return _map(_data(res));
  }

  /// GET /api/v1/verifications/ifsc/{ifsc} — bankName, branchName, …
  Future<Map<String, dynamic>> lookupIfsc(String ifsc) async {
    final res = await _dio
        .get('/api/v1/verifications/ifsc/${Uri.encodeComponent(ifsc)}');
    return _map(_data(res));
  }

  // ── Emergency contacts ────────────────────────────────────────────────────
  Future<List<Map<String, dynamic>>> listEmergencyContacts(
      int employeeId) async {
    final res =
        await _dio.get('/api/v1/employees/$employeeId/emergency-contacts');
    return _rows(_data(res));
  }

  Future<void> addEmergencyContact(
      int employeeId, Map<String, dynamic> payload) async {
    await _dio.post('/api/v1/employees/$employeeId/emergency-contacts',
        data: payload);
  }

  Future<void> updateEmergencyContact(
      int employeeId, int contactId, Map<String, dynamic> payload) async {
    await _dio.put(
        '/api/v1/employees/$employeeId/emergency-contacts/$contactId',
        data: payload);
  }

  // ── Documents ─────────────────────────────────────────────────────────────
  // POST /api/v1/documents/list — newest first, this employee's only
  Future<List<Map<String, dynamic>>> listDocuments(int employeeId) async {
    final res = await _dio.post('/api/v1/documents/list', data: {
      'page': 0,
      'size': 200,
      'sortBy': 'uploadedAt',
      'sortDir': 'DESC',
      'filters': {'employeeId': employeeId},
    });
    return _rows(_data(res));
  }

  // POST /api/v1/documents/upload (multipart: file, employeeId,
  //      documentCategory, documentType, replaceExisting)
  Future<Map<String, dynamic>> uploadDocument({
    required int employeeId,
    required String documentCategory,
    required String documentType,
    required Uint8List bytes,
    required String filename,
    required String mimeType,
  }) async {
    final type = mimeType.split('/');
    final form = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes,
          filename: filename, contentType: DioMediaType(type.first, type.last)),
      'employeeId': employeeId.toString(),
      'documentCategory': documentCategory,
      'documentType': documentType,
      'replaceExisting': 'true',
    });
    final res = await _dio.post('/api/v1/documents/upload', data: form);
    return _map(_data(res));
  }

  // GET /api/v1/documents/{id}/download
  Future<Uint8List> downloadDocument(int documentId) async {
    final res = await _dio.get('/api/v1/documents/$documentId/download',
        options: _bytes);
    return Uint8List.fromList(res.data as List<int>);
  }

  // ── Payslips ──────────────────────────────────────────────────────────────
  // GET /api/v1/payslips/{employeeId}?financialYear=
  Future<List<Map<String, dynamic>>> listPayslips(
      int employeeId, int financialYear) async {
    final res = await _dio.get('/api/v1/payslips/$employeeId',
        queryParameters: {'financialYear': financialYear});
    return _rows(_data(res));
  }

  // GET /api/v1/payslips/{employeeId}/{month}/{year}
  Future<Map<String, dynamic>> getPayslip(
      int employeeId, int month, int year) async {
    final res = await _dio.get('/api/v1/payslips/$employeeId/$month/$year');
    return _map(_data(res));
  }

  // GET /api/v1/payslips/{employeeId}/{month}/{year}/download
  Future<Uint8List> downloadPayslip(int employeeId, int month, int year) async {
    final res = await _dio.get(
        '/api/v1/payslips/$employeeId/$month/$year/download',
        options: _bytes);
    return Uint8List.fromList(res.data as List<int>);
  }

  // ── Leave ─────────────────────────────────────────────────────────────────
  // GET /api/v1/leave-balances/{employeeId}?financialYear=
  Future<List<Map<String, dynamic>>> leaveBalances(
      int employeeId, int financialYear) async {
    final res = await _dio.get('/api/v1/leave-balances/$employeeId',
        queryParameters: {'financialYear': financialYear});
    final d = _data(res);
    if (d is List) return _rows(d);
    if (d is Map) return [Map<String, dynamic>.from(d)];
    return [];
  }

  // POST /api/v1/leave-requests/list — your latest 10
  Future<List<Map<String, dynamic>>> recentLeaveRequests(int employeeId) async {
    final res = await _dio.post('/api/v1/leave-requests/list', data: {
      'page': 0,
      'size': 10,
      'sortBy': 'createdAt',
      'sortDir': 'DESC',
      'filters': {'employeeId': employeeId},
    });
    return _rows(_data(res));
  }

  // POST /api/v1/leave-types/list — for the Paid / Unpaid tag
  Future<List<Map<String, dynamic>>> leaveTypes() async {
    final res = await _dio.post('/api/v1/leave-types/list', data: {
      'page': 0,
      'size': 200,
      'sortBy': 'leaveTypeName',
      'sortDir': 'ASC',
      'filters': {},
    });
    return _rows(_data(res));
  }

  // GET /api/v1/leave-balances/openings/{employeeId}?financialYear=
  Future<Map<String, dynamic>> leaveOpenings(
      int employeeId, int financialYear) async {
    final res = await _dio.get('/api/v1/leave-balances/openings/$employeeId',
        queryParameters: {'financialYear': financialYear});
    return _map(_data(res));
  }

  // ── Attendance (the employee-profile attendance tab) ──────────────────────
  // GET /api/v1/attendance/{employeeId}/monthly-summary?month&year
  Future<Map<String, dynamic>?> monthlySummary(
      int employeeId, int month, int year) async {
    final res = await _dio.get('/api/v1/attendance/$employeeId/monthly-summary',
        queryParameters: {'month': month, 'year': year});
    final d = _data(res);
    return d is Map ? Map<String, dynamic>.from(d) : null;
  }

  // GET /api/v1/attendance/ledger?employeeId&from&to
  Future<List<Map<String, dynamic>>> attendanceLedger(
      int employeeId, String from, String to) async {
    final res = await _dio.get('/api/v1/attendance/ledger',
        queryParameters: {'employeeId': employeeId, 'from': from, 'to': to});
    return _rows(_data(res));
  }

  // ── Active sessions ───────────────────────────────────────────────────────
  // POST /api/v1/auth/sessions/list  ·  DELETE /api/v1/auth/sessions/{id}
  Future<List<Map<String, dynamic>>> listSessions() async {
    final res = await _dio.post('/api/v1/auth/sessions/list', data: {});
    return _rows(_data(res));
  }

  Future<void> deleteSession(String sessionId) async {
    await _dio.delete('/api/v1/auth/sessions/$sessionId');
  }

  // ── Notifications ─────────────────────────────────────────────────────────
  // POST /api/v1/notifications/list {page, size, filters}
  Future<PagedList> listNotifications({
    required int page,
    required int size,
    Map<String, dynamic> filters = const {},
  }) async {
    final res = await _dio.post('/api/v1/notifications/list',
        data: {'page': page, 'size': size, 'filters': filters});
    return _paged(res);
  }

  // GET /api/v1/notifications/unread-count → data.unreadCount
  Future<int> unreadCount() async {
    final res = await _dio.get('/api/v1/notifications/unread-count');
    final d = _data(res);
    return d is Map ? _int(d['unreadCount']) : 0;
  }

  // PATCH /api/v1/notifications/{id}/read
  Future<void> markRead(dynamic notificationId) async {
    await _dio.patch('/api/v1/notifications/$notificationId/read');
  }

  // PATCH /api/v1/notifications/read-all
  Future<void> markAllRead() async {
    await _dio.patch('/api/v1/notifications/read-all');
  }
}

/// Saves a downloaded file (a PDF, a picture). On the web the browser
/// downloads it; on a phone the system "Save to" screen opens so you choose
/// where it goes (Downloads, Drive, …). Returns where it went — '' on the web,
/// null when you cancelled.
Future<String?> saveDownloadedFile(Uint8List bytes, String filename) async {
  final dot = filename.lastIndexOf('.');
  final name = dot > 0 ? filename.substring(0, dot) : filename;
  final ext = dot > 0 ? filename.substring(dot + 1).toLowerCase() : '';
  final mime = ext == 'pdf'
      ? MimeType.pdf
      : (ext == 'png'
          ? MimeType.png
          : (ext == 'jpg' || ext == 'jpeg')
              ? MimeType.jpeg
              : MimeType.other);
  if (kIsWeb) {
    await FileSaver.instance
        .saveFile(name: name, bytes: bytes, ext: ext, mimeType: mime);
    return '';
  }
  return FileSaver.instance
      .saveAs(name: name, bytes: bytes, ext: ext, mimeType: mime);
}
