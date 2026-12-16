import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'hippo_api_crypto.dart';

// ═══════════════════════════════════════════════════════════════════════════════
// API ENCRYPTION — follows the SERVER's switch (MOBILE_APP_API_ENCRYPTION.md §2–§5)
//
// There is no setting in the app and no build flag: one APK works against every
// server. The app asks GET {auth base}/api/v1/crypto/config before its first
// API call and does what the answer says:
//
//   OFF (or no keyId / publicKey, or the call fails) → plain, exactly as today
//   ON / REQUIRED                                    → every /api/ call encrypted
//
// So the same build talks plain to a test server that is OFF and encrypted to
// production when it is ON or REQUIRED — nothing to rebuild, nothing to switch.
//
// The session key lives in memory only: a new one at every app start, after
// logout, and after an ENCRYPTION_REQUIRED / ENCRYPTION_KEY_UNKNOWN refusal.
// ═══════════════════════════════════════════════════════════════════════════════
class ApiEncryption {
  ApiEncryption._();

  static const configPath = '/api/v1/crypto/config';

  /// For a multipart call with a JSON part (punch-in / punch-out's "request"):
  /// put `{partName: plainJson}` in the call's `Options.extra` under this key.
  /// When the switch is ON / REQUIRED that part is sealed, still sent as
  /// application/json; the photo and any other part stay as they are (§3.6).
  static const jsonPartsKey = 'encJsonParts';

  /// The address the config is read from — the AUTH module's base, the same
  /// one login uses. Set by ApiClient.init().
  static String Function()? baseUrlProvider;

  static HippoApiCrypto? _crypto;
  static bool _ready = false;
  static Future<void>? _settingUp;

  /// Set by an ENCRYPTION_REQUIRED refusal: encrypt from then on, even if the
  /// config says OFF (§5).
  static bool _forceOn = false;

  /// The server's last reported mode — for diagnostics only.
  static String mode = 'OFF';

  /// The current session, or null = send plain.
  static HippoApiCrypto? get current => _crypto;

  /// Reads the switch the first time it is needed — i.e. before the first API
  /// call of the run (login or session restore).
  static Future<void> ensureReady() => _ready ? Future.value() : setUp();

  /// Read the config again and make a NEW session key. Single-flight: calls
  /// that arrive together share one config request.
  static Future<void> setUp() {
    final running = _settingUp;
    if (running != null) return running;
    final f = _doSetUp();
    _settingUp = f;
    f.whenComplete(() => _settingUp = null).ignore();
    return f;
  }

  /// After logout (and when a session ends): forget the session key; the next
  /// call reads the config again and makes a new one.
  static void reset() {
    _crypto = null;
    _ready = false;
  }

  static void _markForceOn() => _forceOn = true;

  static Future<void> _doSetUp() async {
    HippoApiCrypto? next;
    try {
      final base = baseUrlProvider?.call();
      if (base != null && base.isNotEmpty) {
        // A plain client: no token, no tenant header, none of the app's
        // interceptors (so no refresh and no logout on an error) — §3 step 1.
        final dio = Dio(BaseOptions(
          baseUrl: base,
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
        ));
        final res = await dio.get(configPath);
        final body = res.data;
        final data = body is Map ? body['data'] : null;
        if (data is Map) {
          mode = (data['mode'] ?? 'OFF').toString().toUpperCase();
          final keyId = data['keyId']?.toString() ?? '';
          final publicKey = data['publicKey']?.toString() ?? '';
          final wants = _forceOn || mode == 'ON' || mode == 'REQUIRED';
          if (wants && keyId.isNotEmpty && publicKey.isNotEmpty) {
            next = HippoApiCrypto.create(keyId, publicKey);
          }
        }
      }
    } catch (_) {
      // Any failure — including 401/404 from a server that predates this
      // feature — means OFF for now (§3 step 1).
    }
    _crypto = next;
    _ready = true;
  }
}

/// Seals requests and opens answers for every call to /api/. Added to the
/// app's Dio (and to the token-refresh Dio, which is a separate client).
class ApiEncryptionInterceptor extends Interceptor {
  /// The client a refused call is repeated on.
  final Dio Function() retryClient;
  ApiEncryptionInterceptor(this.retryClient);

  // Kept on the request so a repeat — the refusal retry here, or the 401
  // refresh retry in the auth interceptor — is sealed AGAIN from the plain
  // body with a new IV. Never the same envelope twice, never an envelope
  // inside an envelope (§9).
  static const _kPlain = '__encPlain';
  static const _kForm = '__encForm';
  static const _kRetried = '__encRetried';

  static const _encHeaders = ['X-Enc-Key-Id', 'X-Enc-Key', 'X-Enc-Zip'];

  static bool _isApi(RequestOptions o) =>
      o.path.contains('/api/') || o.uri.path.contains('/api/');

  static bool _isConfig(RequestOptions o) =>
      o.path.contains(ApiEncryption.configPath);

  static bool _isLogout(RequestOptions o) =>
      o.path.contains('/api/v1/auth/logout');

  /// JSON-shaped bodies are sealed. Bytes, streams and files are not.
  static bool _isJsonBody(Object? d) =>
      d is Map || d is String || (d is List && d is! TypedData);

  @override
  void onRequest(
      RequestOptions options, RequestInterceptorHandler handler) async {
    if (!_isApi(options) || _isConfig(options)) {
      handler.next(options);
      return;
    }
    await ApiEncryption.ensureReady();
    final crypto = ApiEncryption.current;

    // A repeat: go back to the original body before deciding anything.
    if (options.extra.containsKey(_kPlain)) {
      options.data = options.extra[_kPlain];
    }
    final keptForm = options.extra[_kForm];
    if (keptForm is FormData) {
      options.data = keptForm.clone();
    } else if (options.data is FormData) {
      // A multipart body can be sent only once, so a copy is kept for a
      // repeat (the refusal retry here, or the 401 refresh retry) — plain or
      // encrypted alike.
      options.extra[_kForm] = (options.data as FormData).clone();
    }
    for (final h in _encHeaders) {
      options.headers.remove(h);
    }

    if (crypto == null) {
      handler.next(options); // OFF — plain, as today
      return;
    }

    options.headers.addAll(crypto.headers);
    final data = options.data;
    if (data is FormData) {
      // Uploads: files and text fields stay as they are (§3 step 6). A JSON
      // part named in jsonPartsKey (punch-in / punch-out's "request") is
      // replaced by its envelope, still application/json.
      final parts = options.extra[ApiEncryption.jsonPartsKey];
      if (parts is Map && parts.isNotEmpty) {
        options.data = _sealJsonParts(data, parts, crypto);
      }
    } else if (data != null && _isJsonBody(data)) {
      options.extra.putIfAbsent(_kPlain, () => data);
      final plain = data is String ? data : jsonEncode(data);
      options.data = crypto.seal(plain);
      options.contentType = Headers.jsonContentType;
    }
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    if (_isLogout(response.requestOptions)) ApiEncryption.reset();
    try {
      response.data = _open(response.data, response.headers);
    } catch (e) {
      handler.reject(DioException(
        requestOptions: response.requestOptions,
        response: response,
        error: e,
        message: "Could not read the server's encrypted answer.",
      ));
      return;
    }
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) async {
    final o = err.requestOptions;
    if (_isLogout(o)) ApiEncryption.reset();

    // Error answers (4xx / 5xx) are encrypted too — open them, so every
    // screen's existing `message` handling keeps working.
    final res = err.response;
    if (res != null) {
      try {
        res.data = _open(res.data, res.headers);
      } catch (_) {/* leave it as it came */}
    }

    final body = res?.data;
    final code = (res?.statusCode == 400 && body is Map)
        ? body['code']?.toString()
        : null;
    final canRepeat =
        code == 'ENCRYPTION_REQUIRED' || code == 'ENCRYPTION_KEY_UNKNOWN';
    if (canRepeat && o.extra[_kRetried] != true && _isApi(o)) {
      // The refused call never reached the server's logic, so one repeat is
      // always safe (§5). Read the config again, new session key, repeat.
      if (code == 'ENCRYPTION_REQUIRED') ApiEncryption._markForceOn();
      await ApiEncryption.setUp();
      o.extra[_kRetried] = true;
      try {
        handler.resolve(await retryClient().fetch(o));
      } on DioException catch (e) {
        handler.next(e); // refused again → its message is shown as usual
      } catch (e) {
        handler.next(DioException(requestOptions: o, error: e));
      }
      return;
    }
    // ENCRYPTION_PAYLOAD_INVALID and everything else: no repeat — the
    // server's message reaches the screen like any other error.
    handler.next(err);
  }

  /// A copy of [src] with each named JSON part replaced by its envelope.
  static FormData _sealJsonParts(
      FormData src, Map<dynamic, dynamic> parts, HippoApiCrypto crypto) {
    final out = FormData();
    out.fields.addAll(src.fields);
    for (final f in src.files) {
      final plain = parts[f.key];
      if (plain is String) {
        out.files.add(MapEntry(
          f.key,
          MultipartFile.fromString(crypto.seal(plain),
              contentType: DioMediaType('application', 'json')),
        ));
      } else {
        out.files.add(f);
      }
    }
    return out;
  }

  /// An envelope → the JSON inside it. Anything else is returned unchanged.
  static dynamic _open(dynamic data, Headers headers) {
    final crypto = ApiEncryption.current;
    if (crypto == null) return data;

    // The usual case: Dio already decoded the JSON.
    if (HippoApiCrypto.isEnvelope(data)) {
      return jsonDecode(crypto.open(data as Map));
    }

    final type = headers.value(Headers.contentTypeHeader) ?? '';
    if (!type.contains('json')) return data; // a file — use it as it is

    // A download read as bytes that failed answers JSON (§8.2).
    if (data is List<int>) {
      final decoded = _tryJson(utf8.decode(data, allowMalformed: true));
      if (HippoApiCrypto.isEnvelope(decoded)) {
        return Uint8List.fromList(utf8.encode(crypto.open(decoded as Map)));
      }
      return data;
    }
    // A call that asked for plain text.
    if (data is String) {
      final decoded = _tryJson(data);
      if (HippoApiCrypto.isEnvelope(decoded)) {
        return crypto.open(decoded as Map);
      }
    }
    return data;
  }

  static Object? _tryJson(String s) {
    try {
      return jsonDecode(s);
    } catch (_) {
      return null;
    }
  }
}
