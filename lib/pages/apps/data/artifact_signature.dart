import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hashes;
import 'package:cryptography/cryptography.dart' as ed;

import '../../../services/http/app_http.dart';

const String _signingKeysDefine = String.fromEnvironment('QU_SIGNING_KEYS');

final Map<String, String> kCatalogSigningKeys = _parseKeys(_signingKeysDefine);

Map<String, String> _parseKeys(String raw) {
  final out = <String, String>{};
  for (final entry in raw.split(',')) {
    final colon = entry.indexOf(':');
    if (colon <= 0) continue;
    final kid = entry.substring(0, colon).trim();
    final key = entry.substring(colon + 1).trim().toLowerCase();
    if (kid.isNotEmpty && key.isNotEmpty) out[kid] = key;
  }
  return Map.unmodifiable(out);
}

/// Which refusal it was. The user is told by this, not by [reason]: a
/// sentence written for the log is not something to match on.
enum ArtifactSignatureFault {
  /// The response carried no signature at all.
  notSigned,

  /// This build was made without `QU_SIGNING_KEYS`, so it trusts no key and
  /// can verify nothing. Updating or retrying does not change that.
  noKeysInBuild,

  /// Signed by a key this build does not list: a server that moved to a new
  /// key, or one this build was never given.
  unknownKey,

  /// The body is not the one the digest header describes.
  digestMismatch,

  /// The signature or the key is not hex of the right length.
  malformed,

  /// Well-formed, and does not verify.
  invalid,
}

class ArtifactSignatureException implements Exception {
  ArtifactSignatureException(this.url, this.fault, this.reason);

  final String url;
  final ArtifactSignatureFault fault;

  /// The refusal in words, for the log.
  final String reason;

  @override
  String toString() => 'ArtifactSignatureException($reason, $url)';
}

Future<Uint8List> verifySignedArtifact(
  Uri uri,
  HttpBytes response, {
  Map<String, String>? keys,
}) async {
  ArtifactSignatureException refuse(
    ArtifactSignatureFault fault,
    String reason,
  ) => ArtifactSignatureException(uri.toString(), fault, reason);

  final sha = response.headers['x-qu-sha256']?.trim().toLowerCase() ?? '';
  final signature = response.headers['x-qu-sign-ed25519']?.trim() ?? '';
  final kid = response.headers['x-qu-kid']?.trim() ?? '';
  if (sha.isEmpty || signature.isEmpty || kid.isEmpty) {
    throw refuse(ArtifactSignatureFault.notSigned, 'not signed');
  }
  final trusted = keys ?? kCatalogSigningKeys;
  final key = trusted[kid];
  if (key == null) {
    throw refuse(
      trusted.isEmpty
          ? ArtifactSignatureFault.noKeysInBuild
          : ArtifactSignatureFault.unknownKey,
      'unknown key "$kid"',
    );
  }

  final digest = hashes.sha256.convert(response.bytes).bytes;
  if (_hex(digest) != sha) {
    throw refuse(
      ArtifactSignatureFault.digestMismatch,
      'sha256 does not match the body',
    );
  }

  final signatureBytes = _unhex(signature);
  final keyBytes = _unhex(key);
  if (signatureBytes == null || signatureBytes.length != 64) {
    throw refuse(ArtifactSignatureFault.malformed, 'malformed signature');
  }
  if (keyBytes == null || keyBytes.length != 32) {
    throw refuse(ArtifactSignatureFault.malformed, 'malformed key "$kid"');
  }
  final valid = await ed.Ed25519().verify(
    digest,
    signature: ed.Signature(
      signatureBytes,
      publicKey: ed.SimplePublicKey(keyBytes, type: ed.KeyPairType.ed25519),
    ),
  );
  if (!valid) {
    throw refuse(ArtifactSignatureFault.invalid, 'signature does not verify');
  }
  return response.bytes;
}

String _hex(List<int> bytes) {
  final out = StringBuffer();
  for (final b in bytes) {
    out.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return out.toString();
}

/// Hex digits and nothing else. `int.tryParse(radix: 16)` alone also takes a
/// sign, so "+f" read as 0x0f and "-f" as a negative a `Uint8List` wraps:
/// a header that is not hex would have been read as one.
final RegExp _hexOnly = RegExp(r'^[0-9a-fA-F]*$');

Uint8List? _unhex(String text) {
  if (text.length.isOdd || !_hexOnly.hasMatch(text)) return null;
  final out = Uint8List(text.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    final byte = int.tryParse(text.substring(i * 2, i * 2 + 2), radix: 16);
    if (byte == null) return null;
    out[i] = byte;
  }
  return out;
}
