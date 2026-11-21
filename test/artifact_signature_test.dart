import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/signing/artifact_signature.dart';

/// A signature header is hex digits and nothing else.
///
/// The reader parsed each pair with `int.tryParse(radix: 16)`, which takes a
/// sign: "+f" read as 0x0f, so a header with a `+` in place of a `0` still
/// verified, and "-f" became a byte nobody sent.
void main() {
  final bytes = Uint8List.fromList([1, 2, 3]);
  final uri = Uri.parse('https://catalog.test/file');
  String hex(List<int> data) =>
      data.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  late String key;
  late String signature;
  late Map<String, String> headers;

  setUpAll(() async {
    final digest = sha256.convert(bytes).bytes;
    final algorithm = Ed25519();
    final pair = await algorithm.newKeyPairFromSeed(List.filled(32, 17));
    key = hex((await pair.extractPublicKey()).bytes);
    signature = hex((await algorithm.sign(digest, keyPair: pair)).bytes);
    headers = {'x-qu-kid': 'test', 'x-qu-sha256': hex(digest)};
  });

  Future<Uint8List> verify(String sign) => verifySignedArtifact(
    uri,
    (bytes: bytes, headers: {...headers, 'x-qu-sign-ed25519': sign}),
    keys: {'test': key},
  );

  Matcher malformed = throwsA(
    isA<ArtifactSignatureException>().having(
      (e) => e.reason,
      'reason',
      'malformed signature',
    ),
  );

  test('the signature as sent verifies', () async {
    expect(await verify(signature), bytes);
  });

  test('a "+" in place of a leading zero is refused as malformed', () async {
    // A byte below 0x10 is written "0x"; "+x" parsed to the same byte, so
    // the signature still verified.
    final at = RegExp(r'^(?:..)*?0').firstMatch(signature)!.end - 1;
    final signed =
        '${signature.substring(0, at)}+${signature.substring(at + 1)}';

    await expectLater(verify(signed), malformed);
  });

  test('a "-f" pair is refused as malformed', () async {
    await expectLater(verify('-f${signature.substring(2)}'), malformed);
  });

  test('upper-case hex is still hex', () async {
    expect(await verify(signature.toUpperCase()), bytes);
  });
}
