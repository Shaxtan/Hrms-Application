import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/painting.dart' show EdgeInsets;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
// hide Response/FormData/MultipartFile — dio owns these types here.
import 'package:get/get.dart' hide Response, FormData, MultipartFile;
import 'package:logger/logger.dart';
import 'api_encryption.dart';

/// Mirrors the web frontend's 3-module consolidated backend topology.
///
///   platform (8080) — auth, settings, notification, approval
///   core     (8081) — employee, document, tracking, dashboard
///   payroll  (8082) — attendance, leave, payroll, compliance, report
/// test endpoints are 'platform': 8090, 'core': 8091, 'payroll': 8092
class ApiClient {
  static const _storage = FlutterSecureStorage();
  static final _logger = Logger();

  static const String _apiHost = 'http://103.139.58.189';
  static const String _apiMode = 'port';

  static const _modulePorts = {'platform': 8080, 'core': 8081, 'payroll': 8082};
  // static const _modulePorts = {'platform': 8090, 'core': 8091, 'payroll': 8092};

  static const _oldToNew = {
    'AUTH': 'platform',
    'SETTINGS': 'platform',
    'NOTIFICATION': 'platform',
    'APPROVAL': 'platform',
    'EMPLOYEE': 'core',
    'DOCUMENT': 'core',
    'TRACKING': 'core',
    'ATTENDANCE': 'payroll',
    'LEAVE': 'payroll',
    'PAYROLL': 'payroll',
    'COMPLIANCE': 'payroll',
    'REPORT': 'payroll',
  };

  static const _prefixTable = [
    ['/api/v1/auth', 'AUTH'],
    ['/api/v1/me/', 'SETTINGS'],
    ['/api/v1/payroll-runs', 'PAYROLL'],
    ['/api/v1/salary-structures', 'PAYROLL'],
    ['/api/v1/salary-revisions', 'PAYROLL'],
    ['/api/v1/employee-salaries', 'PAYROLL'],
    ['/api/v1/payslips', 'PAYROLL'],
    ['/api/v1/payroll', 'PAYROLL'],
    ['/api/v1/employee-shifts', 'ATTENDANCE'],
    ['/api/v1/shifts', 'ATTENDANCE'],
    ['/api/v1/attendance', 'ATTENDANCE'],
    ['/api/v1/employees', 'EMPLOYEE'],
    ['/api/v1/deployments', 'EMPLOYEE'],
    ['/api/v1/dashboard', 'EMPLOYEE'],
    ['/api/v1/leave-requests', 'LEAVE'],
    ['/api/v1/leave-balances', 'LEAVE'],
    ['/api/v1/leave-types', 'LEAVE'],
    ['/api/v1/public-holidays', 'LEAVE'],
    ['/api/v1/leave', 'LEAVE'],
    ['/api/v1/approvals', 'PAYROLL'],
    ['/api/v1/pf-contributions', 'COMPLIANCE'],
    ['/api/v1/pf-challans', 'COMPLIANCE'],
    ['/api/v1/esic-challans', 'COMPLIANCE'],
    ['/api/v1/challans', 'COMPLIANCE'],
    ['/api/v1/compliance', 'COMPLIANCE'],
    ['/api/v1/document-templates', 'DOCUMENT'],
    ['/api/v1/documents', 'DOCUMENT'],
    ['/api/v1/notification-templates', 'NOTIFICATION'],
    ['/api/v1/notifications', 'NOTIFICATION'],
    ['/api/v1/geofences', 'TRACKING'],
    ['/api/v1/tracking', 'TRACKING'],
    ['/api/v1/work-locations', 'SETTINGS'],
    ['/api/v1/departments', 'SETTINGS'],
    ['/api/v1/designations', 'SETTINGS'],
    ['/api/v1/tenant-features', 'SETTINGS'],
    ['/api/v1/tenants', 'SETTINGS'],
    ['/api/v1/users', 'SETTINGS'],
    ['/api/v1/access', 'SETTINGS'],
    ['/api/v1/branches', 'SETTINGS'],
    ['/api/v1/client-companies', 'SETTINGS'],
    ['/api/v1/menu', 'SETTINGS'],
    ['/api/v1/platform', 'SETTINGS'],
    ['/api/v1/admin', 'SETTINGS'],
    ['/api/v1/jobs', 'SETTINGS'],
    ['/api/v1/settings', 'SETTINGS'],
    // IFSC / bank lookups live on the platform module (8090). Without this
    // entry resolveServiceUrl() returns null and the call has no base URL.
    ['/api/v1/verifications', 'SETTINGS'],
    ['/api/v1/reports', 'REPORT'],
  ];

  static late Dio _dio;

  static String _makeModuleUrl(String module) {
    final host = _apiHost.replaceAll(RegExp(r'/+$'), '');
    return _apiMode == 'path'
        ? '$host/svc/$module'
        : '$host:${_modulePorts[module]}';
  }

  static String _makeServiceUrl(String key) {
    final module = _oldToNew[key];
    if (module == null) throw Exception('Unknown service key: $key');
    return _makeModuleUrl(module);
  }

  static String? resolveServiceUrl(String? path) {
    if (path == null) return null;
    for (final e in _prefixTable) {
      if (path.startsWith(e[0])) return _makeServiceUrl(e[1]);
    }
    return null;
  }

  static String get authBaseUrl => _makeServiceUrl('AUTH');

  static void init() {
    _dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 30),
      receiveTimeout: const Duration(seconds: 30),
      headers: {
        'Content-Type': 'application/json',
        'Accept': 'application/json'
      },
    ));
    enableBrowserCredentials(_dio);
    // The encryption switch is read from the AUTH module — the address login
    // uses — before the first API call. Nothing to configure in the app.
    ApiEncryption.baseUrlProvider = () => authBaseUrl;
    _dio.interceptors.addAll([
      _ServiceRouterInterceptor(),
      _AuthInterceptor(),
      // After the router (needs the resolved address) and after auth (adds
      // its headers first). Seals JSON bodies and opens answers ONLY when the
      // server's switch is ON or REQUIRED; when OFF it does nothing at all.
      ApiEncryptionInterceptor(() => _dio),
      _LoggingInterceptor(_logger),
    ]);
  }

  /// The refresh token is an **HttpOnly cookie** issued by the Auth Service at
  /// login — the login response body never contains it (same as the web
  /// portal). On Flutter Web the browser will only send that cookie
  /// cross-origin when the XHR has `withCredentials`, so turn it on. Without
  /// this every /auth/refresh call arrives with no credential and fails,
  /// which forced a logout on the first 401 after the access token expired.
  ///
  /// Accessed dynamically so this file still compiles for Android/iOS, where
  /// the adapter has no `withCredentials` property.
  static void enableBrowserCredentials(Dio dio) {
    if (!kIsWeb) return;
    try {
      (dio.httpClientAdapter as dynamic).withCredentials = true;
    } catch (_) {
      // Adapter doesn't expose it — nothing to do.
    }
  }

  /// Re-arm the interceptor after a successful login. The session-expiry latch
  /// below is sticky by design, so it must be cleared when a new session
  /// starts or the very first 401 of that session would be swallowed.
  static void resetSessionExpiry() => _AuthInterceptor.resetSessionExpiry();

  // ── Session keep-alive support ────────────────────────────────────────────
  // The 401 interceptor below refreshes REACTIVELY: it only runs once a
  // request has already failed. That is too late for someone part-way through
  // a long form — the request that 401s is their save. These let
  // SessionManager refresh BEFORE the token dies, so an active user never
  // meets a 401 at all.

  /// When the access token expires, read from its own `exp` claim.
  /// Null when there is no token or the claim is missing/unparseable.
  static DateTime? accessTokenExpiry([String? token]) {
    if (token == null || token.isEmpty) return null;
    final exp = decodeJwtPayload(token)['exp'];
    final secs = exp is int ? exp : int.tryParse(exp?.toString() ?? '');
    if (secs == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(secs * 1000, isUtc: true)
        .toLocal();
  }

  /// Whether a refresh is even possible on this platform.
  ///
  /// On web the browser replays the HttpOnly cookie, so refresh is always
  /// available. On mobile Dio has no cookie store, so refresh works only if
  /// the cookie was captured from a Set-Cookie header at login — and if the
  /// backend never sends one to this client, NOTHING keeps the session alive
  /// past the token's 15 minutes. Surfacing it makes that diagnosable instead
  /// of looking like a random logout.
  static Future<bool> hasRefreshCredential() async {
    if (kIsWeb) return true;
    final stored = await _storage.read(key: 'refresh_token');
    return stored != null && stored.isNotEmpty;
  }

  /// Mint a fresh access token and persist it. Returns null if refresh is not
  /// possible or the server refused. Never redirects — the caller decides.
  static Future<String?> refreshAccessToken() async {
    try {
      final token = await _AuthInterceptor.performRefresh();
      if (token == null || token.isEmpty) return null;
      await _storage.write(key: 'auth_token', value: token);
      return token;
    } catch (_) {
      return null;
    }
  }

  static Dio get instance => _dio;

  // ── Refresh credential (mobile) ───────────────────────────────────────────
  // Android/iOS have no cookie store, so the refresh cookie is captured from
  // Set-Cookie and replayed by hand on /auth/refresh. Three things made that
  // fail and log the user out ~15 minutes in, mid-onboarding:
  //  1. Only a cookie named exactly `refreshToken` was recognised. Any other
  //     name (refresh_token, REFRESH_TOKEN, hrms_refresh…) was never stored,
  //     so there was nothing to refresh with when the token ran out.
  //  2. Only the LOGIN response was read. /auth/refresh goes through its own
  //     Dio without this interceptor, so a refresh cookie the server ROTATES
  //     on every refresh was thrown away, and the next refresh replayed a
  //     dead one.
  //  3. The keep-alive timer and a 401 could refresh at the same moment,
  //     both spending the same (single-use) refresh cookie — the loser
  //     failed and ended the session. Refresh is now single-flight.
  static const _refreshValueKey = 'refresh_token';
  static const _refreshNameKey = 'refresh_cookie_name';
  static final _refreshCookieRe = RegExp(
      r'(?:^|[\s,;])([A-Za-z0-9_\-]*refresh[A-Za-z0-9_\-]*)=([^;,\s]*)',
      caseSensitive: false);

  /// Store the refresh cookie from a response, whatever its exact name.
  /// Ignores the empty "delete me" cookie a logout sends.
  static Future<void> captureRefreshCookie(Headers headers) async {
    if (kIsWeb) return; // the browser keeps HttpOnly cookies itself
    final values = headers.map['set-cookie'];
    if (values == null) return;
    for (final c in values) {
      final m = _refreshCookieRe.firstMatch(c);
      if (m == null) continue;
      final name = m.group(1)!;
      final value = m.group(2) ?? '';
      if (value.isEmpty) continue;
      await _storage.write(key: _refreshValueKey, value: value);
      await _storage.write(key: _refreshNameKey, value: name);
      return;
    }
  }

  /// Why the last refresh failed — shown when a session ends, so a logout
  /// is never a mystery again. Null after a successful refresh.
  static String? lastRefreshError;

  // ── JWT Decode (mirrors web jwtUtils.js) ────────────────────────────────
  static Map<String, dynamic> decodeJwtPayload(String token) {
    try {
      final parts = token.split('.');
      if (parts.length != 3) return {};
      String seg = parts[1].replaceAll('-', '+').replaceAll('_', '/');
      switch (seg.length % 4) {
        case 2:
          seg += '==';
          break;
        case 3:
          seg += '=';
          break;
      }
      return jsonDecode(utf8.decode(base64Decode(seg))) as Map<String, dynamic>;
    } catch (_) {
      return {};
    }
  }

  static String? getTenantIdFromToken(String? token) {
    if (token == null) return null;
    final p = decodeJwtPayload(token);
    return (p['tenantId'] ?? p['tenant_id'])?.toString();
  }

  static String? getBranchIdFromToken(String? token) {
    if (token == null) return null;
    final p = decodeJwtPayload(token);
    return (p['activeBranchId'] ?? p['branchId'] ?? p['branch_id'])?.toString();
  }

  static List<String> getRolesFromToken(String? token) {
    if (token == null) return [];
    final p = decodeJwtPayload(token);
    if (p['roles'] is List)
      return (p['roles'] as List).map((e) => e.toString()).toList();
    if (p['role'] is String) return [p['role']];
    return [];
  }

  static int? getEmployeeIdFromToken(String? token) {
    if (token == null) return null;
    final p = decodeJwtPayload(token);
    final v = p['employeeId'] ?? p['employee_id'];
    return v is int ? v : (v != null ? int.tryParse(v.toString()) : null);
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
class _ServiceRouterInterceptor extends Interceptor {
  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final base = ApiClient.resolveServiceUrl(options.path);
    if (base != null) options.baseUrl = base;
    handler.next(options);
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
class _AuthInterceptor extends Interceptor {
  static const _storage = FlutterSecureStorage();
  static const _publicPaths = [
    '/api/v1/auth/login',
    '/api/v1/auth/refresh',
    '/api/v1/auth/forgot-password',
    '/api/v1/auth/reset-password',
    '/api/v1/auth/validate-reset-token',
  ];
  static bool _isPublic(String? url) =>
      url != null && _publicPaths.any((p) => url.contains(p));

  bool _isRefreshing = false;
  final List<({RequestOptions options, ErrorInterceptorHandler handler})>
      _failedQueue = [];

  /// Sticky latch — once a session expiry has been handled, every later 401 is
  /// dropped silently instead of triggering another wipe + redirect.
  ///
  /// why: when the access token expires the app usually has several requests
  /// in flight (dashboard summary, employee list, attendance, approvals…).
  /// Each one 401s. Without this latch each of those independently ran the
  /// refresh → fail → deleteAll → Get.offAllNamed('/login') path, so the user
  /// was bounced to the login screen several times in a row — the "app
  /// refreshing randomly" symptom. The web portal solves this exact problem
  /// with its `sessionExpiredHandled` flag; this mirrors it.
  static bool _sessionExpired = false;

  static void resetSessionExpiry() => _sessionExpired = false;

  @override
  void onRequest(
      RequestOptions options, RequestInterceptorHandler handler) async {
    // This runs on EVERY request. The three keys used to be read one after
    // another — three serial round trips into the Keystore-backed store before
    // the request could even leave — so the dashboard's burst of calls after
    // login queued up a dozen of them. Read together, they cost one wait.
    final stored = await Future.wait([
      _storage.read(key: 'auth_token'),
      _storage.read(key: 'tenant_id'),
    ]);
    final token = stored[0];
    if (token != null && !_isPublic(options.path)) {
      options.headers['Authorization'] = 'Bearer $token';
      // Prefer stored; fall back to JWT decode (same as web interceptor)
      final tenantId = stored[1] ?? ApiClient.getTenantIdFromToken(token);
      options.headers['X-Tenant-ID'] = tenantId ?? '0';
      // NO X-Branch-ID on data requests — matching the portal exactly.
      //
      // The portal's axiosInstance deletes X-Branch-ID / X-Client-ID /
      // X-Department-ID from every data request ("this bundle never sends them
      // on data requests"); with no scope header at all the server returns ALL
      // client companies the user can reach. The backend still honours the old
      // header for compatibility (DEC-04), so sending it here silently narrowed
      // the dashboard summary AND the employee list to a single branch — the
      // app and the portal were answering two different questions, which is
      // why the cards and the list disagreed.
      //
      // The one place X-Branch-ID belongs is the token refresh (performRefresh
      // below), where it keeps the active-branch claim on the re-issued token —
      // the portal does exactly the same there, and that is left unchanged.
    }
    if (options.data is FormData) options.headers.remove('Content-Type');
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) async {
    // Capture the refresh cookie on mobile. Browsers hide Set-Cookie from JS
    // (there the HttpOnly cookie is replayed automatically by
    // withCredentials), but on Android/iOS Dio has no cookie store at all, so
    // we persist it ourselves and replay it on /auth/refresh.
    // Any refresh-named cookie, from any response (see captureRefreshCookie).
    await ApiClient.captureRefreshCookie(response.headers);
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) async {
    final isAuthError = err.response?.statusCode == 401;
    if (!isAuthError || _isPublic(err.requestOptions.path)) {
      handler.next(err);
      return;
    }

    // Session already declared dead — swallow the rest of the 401 burst
    // instead of wiping storage and redirecting once per failed request.
    if (_sessionExpired) {
      handler.next(err);
      return;
    }

    // Never retry the same request twice (mirrors the web's `_retry` flag).
    if (err.requestOptions.extra['__retried'] == true) {
      await _expireSession();
      handler.next(err);
      return;
    }

    if (_isRefreshing) {
      _failedQueue.add((options: err.requestOptions, handler: handler));
      return;
    }

    _isRefreshing = true;
    // Guards against completing `handler` twice if anything after the retry
    // throws — a handler may only be resolved or rejected once.
    var resolved = false;
    try {
      final newToken = await _performRefresh();
      if (newToken == null || newToken.isEmpty) {
        throw Exception('Refresh did not return an access token');
      }
      await _storage.write(key: 'auth_token', value: newToken);

      // Retry the original request once, through the configured client so the
      // service-router and logging interceptors still apply.
      err.requestOptions.headers['Authorization'] = 'Bearer $newToken';
      err.requestOptions.extra['__retried'] = true;
      final retried = await ApiClient.instance.fetch(err.requestOptions);
      resolved = true;
      handler.resolve(retried);

      for (final q in _failedQueue) {
        q.options.headers['Authorization'] = 'Bearer $newToken';
        q.options.extra['__retried'] = true;
        try {
          q.handler.resolve(await ApiClient.instance.fetch(q.options));
        } catch (e) {
          q.handler.reject(e is DioException
              ? e
              : DioException(requestOptions: q.options, error: e));
        }
      }
    } catch (_) {
      // Refresh is not possible (expired / missing refresh cookie). Wipe the
      // session once and send the user to login — exactly once, thanks to the
      // latch set inside _expireSession().
      await _expireSession();
      if (!resolved) handler.next(err);
      for (final q in _failedQueue) {
        q.handler.next(err);
      }
    } finally {
      _isRefreshing = false;
      _failedQueue.clear();
    }
  }

  /// POST /api/v1/auth/refresh carrying whatever credential this platform has.
  /// Returns null when there is nothing to send, so the caller fails fast
  /// instead of burning a round-trip that can never succeed.
  Future<String?> _performRefresh() => performRefresh();

  /// Static so SessionManager can refresh proactively without going through a
  /// failed request first. Same call the 401 path makes.
  static Future<String?>? _refreshInFlight;

  /// Single-flight: every caller arriving while a refresh is running shares
  /// that one call, so a single-use refresh cookie is never spent twice.
  static Future<String?> performRefresh() {
    final running = _refreshInFlight;
    if (running != null) return running;
    final f = _doRefresh();
    _refreshInFlight = f;
    f.whenComplete(() => _refreshInFlight = null).ignore();
    return f;
  }

  static Future<String?> _doRefresh() async {
    final stored = await _storage.read(key: 'refresh_token');
    final cookieName =
        await _storage.read(key: 'refresh_cookie_name') ?? 'refreshToken';

    // On web the browser replays the HttpOnly cookie itself (withCredentials),
    // so an empty store is fine. On mobile, no captured cookie means refresh
    // is impossible — don't call the endpoint at all.
    if (!kIsWeb && (stored == null || stored.isEmpty)) {
      ApiClient.lastRefreshError = 'no refresh cookie was received at sign-in';
      return null;
    }

    final refreshDio = Dio(BaseOptions(
      baseUrl: ApiClient.authBaseUrl,
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 15),
    ));
    ApiClient.enableBrowserCredentials(refreshDio);
    // The token refresh is an ordinary /api/ call: when the server's switch
    // is ON or REQUIRED it must be encrypted like every other call, or a
    // REQUIRED server refuses it and the session ends (encryption doc §5).
    refreshDio.interceptors.add(ApiEncryptionInterceptor(() => refreshDio));

    // Forward the active branch so the re-issued token keeps the current
    // branch scope instead of resetting to the home branch (web parity).
    final branchId = await _storage.read(key: 'branch_id');

    final Response res;
    try {
      res = await refreshDio.post(
        '/api/v1/auth/refresh',
        data: const <String, dynamic>{},
        options: Options(headers: {
          // Replayed under the name the server used when it set it.
          if (!kIsWeb && stored != null) 'Cookie': '$cookieName=$stored',
          if (branchId != null) 'X-Branch-ID': branchId,
        }),
      );
    } on DioException catch (e) {
      final d = e.response?.data;
      final msg = d is Map ? d['message']?.toString() : null;
      ApiClient.lastRefreshError = e.response == null
          ? 'the refresh got no answer'
          : 'refresh refused (${e.response?.statusCode}'
              '${msg != null && msg.isNotEmpty ? ': $msg' : ''})';
      rethrow;
    }

    // A refresh cookie ROTATED by this answer must replace the old one, or
    // the next refresh replays a cookie the server has already retired.
    await ApiClient.captureRefreshCookie(res.headers);
    final data = res.data is Map ? res.data['data'] : null;
    final bodyRefresh = data is Map ? data['refreshToken']?.toString() : null;
    if (!kIsWeb && bodyRefresh != null && bodyRefresh.isNotEmpty) {
      await _storage.write(key: 'refresh_token', value: bodyRefresh);
    }

    final token = data is Map ? data['accessToken'] as String? : null;
    if (token != null && token.isNotEmpty) ApiClient.lastRefreshError = null;
    return token;
  }

  /// Idempotent "the session is over" handler: latch, clear storage, redirect
  /// once. Every later 401 short-circuits on the latch.
  Future<void> _expireSession() async {
    if (_sessionExpired) return;
    _sessionExpired = true;
    try {
      await _storage.deleteAll();
    } catch (_) {}
    // The session is over: the next sign-in gets a new encryption session key.
    ApiEncryption.reset();
    _redirectToLogin();
    // Say WHY — a silent bounce to the login page looked like a random crash.
    final why = ApiClient.lastRefreshError;
    try {
      Get.snackbar(
        'Session expired',
        why == null
            ? 'Please sign in again.'
            : 'Please sign in again. (Could not renew the session: $why.)',
        snackPosition: SnackPosition.BOTTOM,
        duration: const Duration(seconds: 6),
        margin: const EdgeInsets.all(16),
      );
    } catch (_) {}
  }

  // Never redirect while the user is already on /login.
  void _redirectToLogin() {
    try {
      final current = Get.currentRoute;
      if (current == '/login' || current == '/') return;
      Get.offAllNamed('/login');
    } catch (_) {
      // Get isn't ready (e.g. cold-start hydration) — safe to ignore; the
      // caller will land on /login on the next navigation attempt.
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
class _LoggingInterceptor extends Interceptor {
  final Logger _logger;
  _LoggingInterceptor(this._logger);
  @override
  void onRequest(RequestOptions o, RequestInterceptorHandler h) {
    _logger.d('→ ${o.method} ${o.baseUrl}${o.path}');
    h.next(o);
  }

  @override
  void onResponse(Response r, ResponseInterceptorHandler h) {
    _logger.d('← ${r.statusCode} ${r.requestOptions.path}');
    h.next(r);
  }

  @override
  void onError(DioException e, ErrorInterceptorHandler h) {
    _logger.e('✕ ${e.response?.statusCode} ${e.requestOptions.path}');
    h.next(e);
  }
}

// ── Shared models ─────────────────────────────────────────────────────────────
class ApiResponse<T> {
  final T? data;
  final String? message;
  final bool success;
  final int? totalRecords;
  final int? page;
  final int? totalPages;
  ApiResponse(
      {this.data,
      this.message,
      this.success = true,
      this.totalRecords,
      this.page,
      this.totalPages});
  factory ApiResponse.fromJson(
          Map<String, dynamic> json, T Function(dynamic) fromJson) =>
      ApiResponse<T>(
        data: json['data'] != null ? fromJson(json['data']) : null,
        message: json['message'],
        success: json['success'] ?? true,
        totalRecords: json['totalRecords'],
        page: json['page'],
        totalPages: json['totalPages'],
      );
}

class ApiFailure {
  final String message;
  final int? statusCode;
  const ApiFailure({required this.message, this.statusCode});
  factory ApiFailure.fromDioException(DioException e) {
    final d = e.response?.data;
    return ApiFailure(
        message: (d is Map ? d['message'] : null) ??
            e.message ??
            'Something went wrong',
        statusCode: e.response?.statusCode);
  }
}
