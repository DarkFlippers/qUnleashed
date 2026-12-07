// The fixture both #514 test files need, in one place with one set of facts.
//
// `documents_root_test.dart` and `storage_root_notice_test.dart` each had
// their own copy of all of this, and the copies had already drifted: the two
// `_Support` docs asserted opposite things about the same base class, one
// saying it answers null and one that it throws. The second is right, and a
// suite that documents both will have a reader trust the wrong one.
//
// `picker_fakes.dart`'s `StubFilePicker` is the house pattern this follows:
// one class with one field per answer, "because the fakes this replaced
// differed by one value each".
import 'dart:io' as io;

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

/// Answers the platform directories a case names, and nothing else.
///
/// The base `PathProviderPlatform` **throws** `UnimplementedError` from every
/// getter, and the default instance is the method-channel one, which throws in
/// a test with no handler. So there is no "answers null" default: a case that
/// wants the chain to find no fallback asks for it with `support: null`, and
/// the chain catches whichever it is either way.
///
/// Installed by [useStubPathProvider], which also restores the previous
/// instance - leaving that to each file's own `tearDown` is how the save and
/// restore ended up written out four times across the suite.
class StubPathProvider extends PathProviderPlatform {
  StubPathProvider({this.documents, this.support, this.temporary});

  /// `getApplicationDocumentsPath`, which on Windows is the known folder the
  /// chain asks for first, and on iOS is the sandbox Documents folder.
  final String? documents;

  /// `getApplicationSupportPath` — the chain's fallback candidate.
  final String? support;

  @override
  Future<String?> getApplicationDocumentsPath() async => documents;

  /// `getTemporaryPath` — where the app's scratch folders go.
  final String? temporary;

  @override
  Future<String?> getApplicationSupportPath() async => support;

  @override
  Future<String?> getTemporaryPath() async => temporary;
}

/// Installs [stub] for the duration of the test.
void useStubPathProvider(StubPathProvider stub) {
  final original = PathProviderPlatform.instance;
  PathProviderPlatform.instance = stub;
  addTearDown(() => PathProviderPlatform.instance = original);
}

/// A scratch directory for one test, deleted when it ends.
///
/// Returns the root the helpers below hang off. The delete is best-effort: a
/// Windows runner can hold a handle open for a moment after the last write,
/// and the folder is under the system temp directory either way.
io.Directory useTempRoot() {
  final tmp = io.Directory.systemTemp.createTempSync('qdocroot');
  addTearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });
  return tmp;
}

/// A directory under [tmp] that exists and will take a child.
io.Directory usableUnder(io.Directory tmp, String name) {
  final dir = io.Directory('${tmp.path}${io.Platform.pathSeparator}$name');
  dir.createSync(recursive: true);
  return dir;
}

/// A directory `create(recursive: true)` genuinely refuses, because its parent
/// is a file.
///
/// The refusal is **real**, which is the point: the chain is exercised by
/// something the OS said no to rather than a stubbed throw. It is not the
/// *same* refusal as production. A probe against Dart 3.13.1 on Windows
/// settled what the fault in QUNLEASHED-5 is and is not: a `Documents` that is
/// merely absent is created by the recursive flag and never fails at all; a
/// file in its place answers `PathExistsException`, which is what this
/// produces; and only an entry that exists and cannot be entered - a dangling
/// junction, a OneDrive placeholder whose sync root is gone - answers the
/// `PathNotFoundException` the issue reports. That last state cannot be built
/// portably from a test, and the chain does not read the errno, so what is
/// covered is the branch and not the cause.
///
/// Cases assert the exception *type*, never a number: the file-in-the-way
/// refusal is `ERROR_ALREADY_EXISTS` (183) on Windows and `EEXIST` (17) on the
/// ubuntu runner, so a number would be a platform claim dressed up as a
/// portable one.
io.Directory blockedUnder(io.Directory tmp, String name) {
  final file = io.File('${tmp.path}${io.Platform.pathSeparator}$name');
  file.writeAsStringSync('not a folder');
  return io.Directory('${file.path}${io.Platform.pathSeparator}Documents');
}

/// The app's own folder inside [parent], as the resolver builds it.
String appFolderIn(io.Directory parent) =>
    '${parent.path}${io.Platform.pathSeparator}qUnleashed';
