import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';

import 'package:hrms_app/core/network/hippo_api_crypto.dart';

void main() {
  final v = jsonDecode(File('test/test-vectors.json').readAsStringSync());
  final Uint8List sessionKey = base64.decode(v['sessionKey']);
  final crypto = HippoApiCrypto.forTests(v['testKey']['keyId'], sessionKey);

  test(
      '1. RSA-OAEP: the locked key opens to the session key (SHA-256 and MGF1 SHA-256)',
      () {
    final rsa = OAEPEncoding.withSHA256(RSAEngine())
      ..init(
          false,
          PrivateKeyParameter<RSAPrivateKey>(_privateKeyFromPkcs8(
              base64.decode(v['testKey']['privateKeyPkcs8']))));
    expect(
        rsa.process(base64.decode(v['lockedSessionKey']['value'])), sessionKey);
  });

  test(
      "2. the server's two answers open to their JSON exactly (the second is zipped)",
      () {
    for (final r in v['responses']) {
      expect(crypto.open(r['envelope']), r['json']);
    }
  });

  test("3. the web app's request opens with enc-v1:req", () {
    expect(_openRequest(sessionKey, v['request']['envelope']),
        v['request']['json']);
  });

  test('4. seal: opens again, a new IV every time, never zipped', () {
    const body = '{"employeeId":3,"note":"made-up ₹ नमस्ते"}';
    final a = jsonDecode(crypto.seal(body));
    final b = jsonDecode(crypto.seal(body));
    expect(_openRequest(sessionKey, a), body);
    expect(a['payload'], isNot(b['payload']));
    expect(a['zip'], isFalse);
  });
}

/// Opens a request envelope the way the server does (tests only — the app never needs this).
String _openRequest(Uint8List sessionKey, Map<dynamic, dynamic> envelope) {
  final message = base64.decode(envelope['payload'] as String);
  final gcm = GCMBlockCipher(AESEngine())
    ..init(
        false,
        AEADParameters(
            KeyParameter(sessionKey),
            128,
            Uint8List.sublistView(message, 0, 12),
            Uint8List.fromList(ascii.encode('enc-v1:req'))));
  return utf8.decode(gcm.process(Uint8List.sublistView(message, 12)));
}

/// The test key's private half (PKCS#8, DER) — tests only.
RSAPrivateKey _privateKeyFromPkcs8(Uint8List der) {
  final r = DerReader(der);
  r.enter(0x30); // PrivateKeyInfo
  r.integer(); // version
  r.skip(0x30); // AlgorithmIdentifier
  r.enter(0x04); // OCTET STRING
  r.enter(0x30); // RSAPrivateKey
  r.integer(); // version
  final n = r.integer();
  r.integer(); // public exponent
  final d = r.integer();
  final p = r.integer();
  final q = r.integer();
  return RSAPrivateKey(n, d, p, q);
}
