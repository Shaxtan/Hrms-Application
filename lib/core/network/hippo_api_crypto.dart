// Hippo HR API encryption — wire format version 1.
// Source: MOBILE_APP_API_ENCRYPTION.md §8.1 (Shivam Malik, 8 Dec 2026), unchanged
// except ONE line: gzip comes from package:archive instead of dart:io, because
// dart:io's gzip throws on Flutter WEB — and the app is also run in Chrome.
// The bytes are identical; the test vectors' zipped answer proves it.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart' show GZipDecoder;
import 'package:pointycastle/export.dart';

/// One encryption session. Make it at app start when the mode is ON or REQUIRED, and again after logout
/// and after an ENCRYPTION_REQUIRED / ENCRYPTION_KEY_UNKNOWN refusal. Keep it in memory only.
class HippoApiCrypto {
  HippoApiCrypto._(this.keyId, this._sessionKey, this._lockedKey);

  /// [keyId] and [publicKeyBase64] are the config's `keyId` and `publicKey`.
  factory HippoApiCrypto.create(String keyId, String publicKeyBase64) {
    final sessionKey = _randomBytes(32); // AES-256
    // RSA-OAEP with SHA-256 and MGF1 SHA-256 — what the server expects.
    final rsa = OAEPEncoding.withSHA256(RSAEngine())
      ..init(
          true,
          PublicKeyParameter<RSAPublicKey>(
              _rsaPublicKey(base64.decode(publicKeyBase64))));
    final locked = rsa.process(sessionKey);
    return HippoApiCrypto._(keyId, sessionKey, base64.encode(locked));
  }

  /// Tests only: a known session key (the test vectors' `sessionKey`).
  HippoApiCrypto.forTests(String keyId, Uint8List sessionKey)
      : this._(keyId, sessionKey, '');

  final String keyId;
  final Uint8List _sessionKey;
  final String _lockedKey;

  /// The three headers for every call to /api/ (not for the config call).
  Map<String, String> get headers => {
        'X-Enc-Key-Id': keyId,
        'X-Enc-Key': _lockedKey,
        'X-Enc-Zip': '1',
      };

  /// The JSON text you would have sent -> the envelope JSON text to send instead.
  String seal(String plainJson) {
    final iv = _randomBytes(12); // a NEW IV for every message
    final gcm = GCMBlockCipher(AESEngine())
      ..init(
          true,
          AEADParameters(
              KeyParameter(_sessionKey), 128, iv, _ad('enc-v1:req')));
    final sealed = gcm.process(
        Uint8List.fromList(utf8.encode(plainJson))); // ciphertext + 16-byte tag
    final message = Uint8List(iv.length + sealed.length)
      ..setAll(0, iv)
      ..setAll(iv.length, sealed);
    return jsonEncode({
      'encrypted': true,
      'v': 1,
      'zip': false,
      'payload': base64.encode(message)
    });
  }

  /// True when an answer's JSON (already decoded) is an envelope.
  static bool isEnvelope(Object? data) =>
      data is Map && data['encrypted'] == true && data['payload'] is String;

  /// An envelope from the server -> the JSON text inside it (unzipped when `zip` is true).
  /// Throws when the envelope was changed or sealed with another key.
  String open(Map<dynamic, dynamic> envelope) {
    if (envelope['v'] != 1)
      throw const FormatException('Unknown API encryption version');
    final message = base64.decode(envelope['payload'] as String);
    final gcm = GCMBlockCipher(AESEngine())
      ..init(
          false,
          AEADParameters(KeyParameter(_sessionKey), 128,
              Uint8List.sublistView(message, 0, 12), _ad('enc-v1:res')));
    List<int> plain = gcm.process(Uint8List.sublistView(message, 12));
    if (envelope['zip'] == true) plain = GZipDecoder().decodeBytes(plain);
    return utf8.decode(plain);
  }

  static Uint8List _ad(String text) => Uint8List.fromList(ascii.encode(text));

  static final Random _random = Random.secure();

  static Uint8List _randomBytes(int length) => Uint8List.fromList(
      List<int>.generate(length, (_) => _random.nextInt(256)));

  /// The config's publicKey: base64 of an X.509 SubjectPublicKeyInfo (DER) holding an RSA key.
  static RSAPublicKey _rsaPublicKey(Uint8List der) {
    final r = DerReader(der);
    r.enter(0x30); // SubjectPublicKeyInfo
    r.skip(0x30); // AlgorithmIdentifier (rsaEncryption)
    r.enter(0x03); // BIT STRING
    r.pos += 1; // its "unused bits" byte
    r.enter(0x30); // RSAPublicKey
    final modulus = r.integer();
    final exponent = r.integer();
    return RSAPublicKey(modulus, exponent);
  }
}

/// A tiny DER reader — just enough for the RSA key formats used here (and in the tests).
class DerReader {
  DerReader(this.bytes);

  final Uint8List bytes;
  int pos = 0;

  /// Steps inside an element with this tag.
  void enter(int tag) {
    _tag(tag);
    _length();
  }

  /// Steps over a whole element with this tag.
  void skip(int tag) {
    _tag(tag);
    final length =
        _length(); // read the length first, then move past the content
    pos += length;
  }

  /// Reads an INTEGER.
  BigInt integer() {
    _tag(0x02);
    final length = _length();
    var value = BigInt.zero;
    for (var i = 0; i < length; i++) {
      value = (value << 8) | BigInt.from(bytes[pos++]);
    }
    return value;
  }

  void _tag(int expected) {
    if (bytes[pos++] != expected)
      throw const FormatException('Unexpected DER tag');
  }

  int _length() {
    final first = bytes[pos++];
    if (first < 0x80) return first;
    var length = 0;
    for (var i = 0; i < (first & 0x7f); i++) {
      length = (length << 8) | bytes[pos++];
    }
    return length;
  }
}
