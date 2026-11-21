import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flipperlib/flipperlib.dart'
    show CommandStatus, FlipperRpcException, Main;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/apps/catalog/widgets/install_failure.dart';
import 'package:qunleashed/services/signing/artifact_signature.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/services/assembler/remote_build_service.dart';
import 'package:qunleashed/services/http/app_http.dart';
import 'package:qunleashed/services/localization/gen/l10n_generated.dart';

void main() {
  final s = lookupL10n(const Locale('en'));
  final notFound = AppHttpException(404, 'https://catalog.test/x', '{}');

  // A signature refusal is built by the verifier itself, so the mapping is
  // pinned to what verifySignedArtifact throws and not to its wording.
  final bytes = Uint8List.fromList([1, 2, 3]);
  final uri = Uri.parse('https://catalog.test/file');
  String hex(List<int> data) =>
      data.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  late String key;
  late Map<String, String> signed;

  setUpAll(() async {
    final digest = sha256.convert(bytes).bytes;
    final algorithm = Ed25519();
    final pair = await algorithm.newKeyPairFromSeed(List.filled(32, 17));
    key = hex((await pair.extractPublicKey()).bytes);
    signed = {
      'x-qu-kid': 'test',
      'x-qu-sha256': hex(digest),
      'x-qu-sign-ed25519': hex(
        (await algorithm.sign(digest, keyPair: pair)).bytes,
      ),
    };
  });

  Future<ArtifactSignatureException> refusal({
    required Map<String, String> keys,
    Map<String, String>? headers,
    List<int>? body,
  }) async {
    try {
      await verifySignedArtifact(uri, (
        bytes: body == null ? bytes : Uint8List.fromList(body),
        headers: headers ?? signed,
      ), keys: keys);
    } on ArtifactSignatureException catch (e) {
      return e;
    }
    fail('verifySignedArtifact accepted it');
  }

  test('each signature refusal says which one it was', () async {
    final other = await Ed25519().newKeyPairFromSeed(List.filled(32, 3));
    final otherKey = hex((await other.extractPublicKey()).bytes);
    final cases = {
      ArtifactSignatureFault.notSigned: await refusal(
        keys: {'test': key},
        headers: const {},
      ),
      ArtifactSignatureFault.noKeysInBuild: await refusal(keys: const {}),
      ArtifactSignatureFault.unknownKey: await refusal(keys: {'other': key}),
      ArtifactSignatureFault.digestMismatch: await refusal(
        keys: {'test': key},
        body: [4],
      ),
      ArtifactSignatureFault.malformed: await refusal(
        keys: {'test': key},
        headers: {...signed, 'x-qu-sign-ed25519': 'zz'},
      ),
      ArtifactSignatureFault.invalid: await refusal(keys: {'test': otherKey}),
    };
    expect(cases.keys.toSet(), ArtifactSignatureFault.values.toSet());
    for (final MapEntry(key: fault, value: e) in cases.entries) {
      expect(e.fault, fault, reason: e.reason);
    }
    expect(cases.map((f, e) => MapEntry(f, installFailureText(s, e))), {
      ArtifactSignatureFault.notSigned: s.appsSignatureNotSigned,
      ArtifactSignatureFault.noKeysInBuild: s.appsSignatureNoKeysInBuild,
      ArtifactSignatureFault.unknownKey: s.appsSignatureUnknownKey,
      ArtifactSignatureFault.digestMismatch: s.appsSignatureRejected,
      ArtifactSignatureFault.malformed: s.appsSignatureRejected,
      ArtifactSignatureFault.invalid: s.appsSignatureRejected,
    });
  });

  test('every install failure says something of its own', () async {
    final said = {
      'signature': installFailureText(
        s,
        await refusal(keys: {'test': key}, body: [9]),
      ),
      'unknown key': installFailureText(s, await refusal(keys: {'other': key})),
      'engine': installFailureText(s, StateError(s.appsErrorNoVersion)),
      'remote build': installFailureText(
        s,
        RemoteBuildException(s.remoteNoBuildApi),
      ),
      'gone': installFailureText(s, CatalogVersionGoneException('v', notFound)),
      'http': installFailureText(s, notFound),
      'catalog': installFailureText(s, AppsCatalogException(0, 'u', 'x')),
      'needs v1': installFailureText(s, CatalogNeedsV1Exception('u')),
      'other': installFailureText(s, const FormatException('odd')),
    };
    expect(said, {
      'signature': s.appsSignatureRejected,
      'unknown key': s.appsSignatureUnknownKey,
      'engine': s.appsErrorNoVersion,
      'remote build': s.remoteNoBuildApi,
      'gone': s.appsErrorVersionGone,
      'http': s.appsErrorCatalogHttp(404),
      'catalog': s.appsErrorCatalogResponse,
      'needs v1': s.appsErrorNeedsV1,
      'other': s.appsErrorInstallFailed('FormatException: odd'),
    });
    expect(said.values.toSet(), hasLength(said.length));
  });

  test('what the Flipper refused is said by its status', () {
    String said(CommandStatus status) =>
        installFailureText(s, FlipperRpcException(Main(commandStatus: status)));
    expect(
      said(CommandStatus.ERROR_STORAGE_NOT_READY),
      s.appsErrorStorageNotReady,
    );
    expect(said(CommandStatus.ERROR_STORAGE_DENIED), s.appsErrorStorageDenied);
    expect(
      said(CommandStatus.ERROR_STORAGE_INTERNAL),
      s.appsErrorStorageInternal,
    );
    // Any other status is named, and the exception's class is not.
    final other = said(CommandStatus.ERROR_STORAGE_EXIST);
    expect(other, s.appsErrorInstallFailed('ERROR_STORAGE_EXIST'));
    expect(other, isNot(contains('FlipperRpcException')));
  });
}
