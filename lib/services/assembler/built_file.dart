import 'dart:typed_data';

import '../../components/codec/fap/info.dart';
import '../signing/artifact_signature.dart';
import '../http/app_http.dart';

/// A built `.fap` or `.fal` and the API of the firmware it was built in,
/// major and minor: what an installed app's `.fim` records as Version Build
/// API.
class BuiltFile {
  const BuiltFile(this.bytes, {required this.buildApi});

  /// One downloaded from a server that signs what it hands out, once the
  /// signature holds: [verifySignedArtifact] throws
  /// [ArtifactSignatureException] otherwise, and nothing unverified comes
  /// back. [keys] is null in the app, which is the ones this build was given.
  static Future<BuiltFile> fromSignedResponse(
    Uri uri,
    HttpBytes response, {
    Map<String, String>? keys,
  }) async => BuiltFile(
    await verifySignedArtifact(uri, response, keys: keys),
    buildApi: apiIn(response.headers),
  );

  /// One downloaded from the official Flipper catalog, which sends no
  /// artifact signature headers. Named so an unchecked download says so
  /// where it is made.
  const BuiltFile.unsigned(this.bytes, {required this.buildApi});

  /// One built on this machine: its own `.fapmeta` says what it was built
  /// against.
  factory BuiltFile.local(List<int> bytes) {
    final info = FapInfo.parse(Uint8List.fromList(bytes));
    return BuiltFile(
      bytes,
      buildApi: info != null && info.isValid ? info.manifest!.api : null,
    );
  }

  /// What our servers send that API in, with every built file they hand
  /// out. The official catalog does not.
  static const apiHeader = 'x-qu-build-api';

  /// The API the headers of a response name, or null when they name none.
  static String? apiIn(Map<String, String> headers) {
    final api = headers[apiHeader]?.trim();
    return api == null || api.isEmpty ? null : api;
  }

  final List<int> bytes;

  /// Null when the server does not send the build API and for one built here
  /// whose `.fapmeta` cannot be read.
  final String? buildApi;
}
