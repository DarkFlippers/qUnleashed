// The catalog's signed downloads, through the path the app takes: the api
// object, `_signed`, `AppHttp` and a real socket.
//
// `artifact_signature_test` and `install_failure_text_test` call
// `verifySignedArtifact` directly, so the download path could drop the call
// and return the bytes unverified with every one of them green. Here each
// refusal is reached the way an install reaches it.
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/signing/artifact_signature.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/pages/apps/data/catalog_server.dart';
import 'package:qunleashed/services/assembler/built_file.dart';

String _hex(List<int> data) =>
    data.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// The headers a catalog sends with [body], signed by [pair] under [kid].
Future<Map<String, String>> _signedHeaders(
  List<int> body,
  SimpleKeyPair pair, {
  String kid = 'test',
}) async {
  final digest = sha256.convert(body).bytes;
  final signature = await Ed25519().sign(digest, keyPair: pair);
  return {
    'x-qu-kid': kid,
    'x-qu-sha256': _hex(digest),
    'x-qu-sign-ed25519': _hex(signature.bytes),
  };
}

void main() {
  final body = Uint8List.fromList(List.generate(64, (i) => i * 3 % 256));
  late SimpleKeyPair trusted;
  late SimpleKeyPair stranger;
  late Map<String, String> keys;

  late HttpServer server;

  /// What the server answers per file name: its body and its headers.
  final served = <String, ({List<int> body, Map<String, String> headers})>{};

  setUpAll(() async {
    trusted = await Ed25519().newKeyPairFromSeed(List.filled(32, 7));
    stranger = await Ed25519().newKeyPairFromSeed(List.filled(32, 9));
    keys = {'test': _hex((await trusted.extractPublicKey()).bytes)};
  });

  setUp(() async {
    served.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    // A loopback server speaks no TLS; the app's own rule is https only.
    CatalogServer.allowHttpForTesting = true;
    addTearDown(() async {
      CatalogServer.allowHttpForTesting = false;
      await server.close(force: true);
    });
    server.listen((request) async {
      final name = request.uri.pathSegments.last;
      final file = served[name];
      if (file == null) {
        request.response.statusCode = 404;
      } else {
        file.headers.forEach(request.response.headers.set);
        request.response.add(file.body);
      }
      await request.response.close();
    });
  });

  AppsCatalogApi catalog({Map<String, String>? signingKeys}) => AppsCatalogApi(
    server: 'http://127.0.0.1:${server.port}',
    api: '88.16',
    target: 'f7',
    signingKeys: signingKeys ?? keys,
  );

  Matcher refusedAs(ArtifactSignatureFault fault) => throwsA(
    isA<ArtifactSignatureException>().having((e) => e.fault, 'fault', fault),
  );

  test('a file served without the signature headers is refused', () async {
    served['plain'] = (body: body, headers: const {});

    await expectLater(
      catalog().fetchAnimationFile('v', 'plain'),
      refusedAs(ArtifactSignatureFault.notSigned),
    );
  });

  test('a file signed by a trusted key comes back as served', () async {
    served['signed'] = (
      body: body,
      headers: await _signedHeaders(body, trusted),
    );

    expect(await catalog().fetchAnimationFile('v', 'signed'), body);
  });

  test('a body changed after it was signed is refused', () async {
    final headers = await _signedHeaders(body, trusted);
    final changed = Uint8List.fromList(body)..[10] ^= 0xff;
    served['changed'] = (body: changed, headers: headers);

    await expectLater(
      catalog().fetchAnimationFile('v', 'changed'),
      refusedAs(ArtifactSignatureFault.digestMismatch),
    );
  });

  test('a signature by another key under the trusted kid is refused', () async {
    // The digest is right, so only the signature check can say no.
    served['forged'] = (
      body: body,
      headers: await _signedHeaders(body, stranger),
    );

    await expectLater(
      catalog().fetchAnimationFile('v', 'forged'),
      refusedAs(ArtifactSignatureFault.invalid),
    );
  });

  test('a build download is held to the same signature', () async {
    final api = catalog();
    final uri = api.buildDownloadUri('v', api: '88.16');
    final name = uri.pathSegments.last;

    served[name] = (body: body, headers: const {BuiltFile.apiHeader: '88.16'});
    await expectLater(
      api.fetchFapBuild('v'),
      refusedAs(ArtifactSignatureFault.notSigned),
    );

    served[name] = (
      body: body,
      headers: {
        ...await _signedHeaders(body, trusted),
        BuiltFile.apiHeader: '88.16',
      },
    );
    final built = await api.fetchFapBuild('v');
    expect(built.bytes, body);
    expect(built.buildApi, '88.16');
  });

  test('without a key map the build\'s own keys are used', () async {
    // None in a test, so a correctly signed file is still refused - for that
    // reason and no other.
    served['signed'] = (
      body: body,
      headers: await _signedHeaders(body, trusted),
    );

    await expectLater(
      AppsCatalogApi(
        server: 'http://127.0.0.1:${server.port}',
        api: '88.16',
        target: 'f7',
      ).fetchAnimationFile('v', 'signed'),
      refusedAs(ArtifactSignatureFault.noKeysInBuild),
    );
  });
}
