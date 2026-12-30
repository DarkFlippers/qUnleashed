// Stand-ins for `file_picker`, and the channels a pick talks to.
//
// Four files each set the picker to a one-method fake before this, spelling
// out the plugin's thirteen-parameter `pickFiles` signature four times and
// repeating four times why the field is set and not restored. This is where
// the next one goes - which is what made the `file_picker` 13 bump one edit
// here instead of five.
//
// What that bump changed, because the shape of these fakes is the shape of the
// API: `FilePicker` became a class of statics in 11.0.0, so the settable seam
// is `FilePickerPlatform.instance`, whose token a subclass inherits from the
// default constructor - no `plugin_platform_interface` mixin and no new dev
// dependency. `FilePickerResult` is gone: `pickFiles` answers
// `List<PlatformFile>` and `pickFile` a `PlatformFile?`. And `PlatformFile`
// can no longer be constructed - see [StubPickedFile].
import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The channel `file_picker` registers, which a pick goes to on Android.
///
/// A test-side copy of a name the *plugin* owns, deliberately not imported
/// from `lib/`: a test that asserts the shim talks on this channel would
/// otherwise agree with the production constant however wrong both were.
/// `folder_pick_test.dart` closes that loop from the other side by driving the
/// plugin's own implementation against this same channel - `FilePickerAndroid`
/// since 12.0.0 split `FilePickerIO` into one package per platform.
const MethodChannel folderPickChannel = MethodChannel(
  'miguelruivo.flutter.plugins.filepicker',
);

/// The channel of this app's own picker on iOS, `ios/Runner/FolderPicker.swift`.
///
/// Copied for the same reason. `ios_folder_picker_guard_test.dart` holds that
/// the Swift side and `lib/` say the same.
const MethodChannel iosFolderPickChannel = MethodChannel(
  'qunleashed/folder_picker',
);

/// Answers [channel] for the duration of the test.
///
/// [path] is what a `dir` call answers - null for a cancelled pick, which is
/// what both mobile platforms report. [failure] is thrown instead, and [gate]
/// holds the answer until it completes, which is a system dialog still on
/// screen. Every call is appended to [calls] when one is given.
///
/// Leaving this uninstalled is not the third state it looks like: an
/// unregistered channel under `flutter_test` does not answer at all, so the
/// future never completes and the case hangs for the whole timeout. A missing
/// plugin is [MissingPluginException] *thrown* from here.
///
/// [onRelease] gets each folder the app gives back, which happens only on iOS.
///
/// [iosFolderPickChannel] answers null to a pick while another is open, as the
/// Swift side does while its picker is on screen.
void answerFolderPick({
  MethodChannel channel = folderPickChannel,
  String? path,
  Object? failure,
  Completer<void>? gate,
  List<MethodCall>? calls,
  void Function(String folder)? onRelease,
}) {
  var open = false;
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (call) async {
        calls?.add(call);
        if (call.method == 'release') {
          onRelease?.call(call.arguments as String);
          return null;
        }
        if (open && channel == iosFolderPickChannel) return null;
        open = true;
        if (gate != null) await gate.future;
        open = false;
        if (failure != null) throw failure;
        return path;
      });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );
}

/// Answers a file pick on Android, as the plugin does when it is told not to
/// copy: with each document's address in place of a path. Every call is appended
/// to [calls], which is where a test sees what it was told.
///
/// [picked] is an address and a name for each, and null for a cancel.
void answerFilePick(List<(String, String)>? picked, {List<MethodCall>? calls}) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(folderPickChannel, (call) async {
    calls?.add(call);
    return picked == null
        ? null
        : [
            for (final (address, name) in picked)
              {'path': address, 'name': name},
          ];
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(folderPickChannel, null),
  );
}

/// A file the platform returned, as the code under test sees it.
///
/// `PlatformFile` is an `abstract base class`, so this extends it rather than
/// implementing it, and `base` requires this class to be `final` in turn. Only
/// [path] and [name] answer. An upload on Android reads `xFile` as well, and
/// [answerFilePick] is for that. Everything else throws, and that is the point - the bytes of
/// a pick are read through `readPickedFile`, which stats and reads the path
/// itself, so a test that started reaching for them would be a regression
/// rather than a surprise.
///
/// **[path] is answered verbatim rather than derived from a [Uri]**, which the
/// base class would otherwise do for us. Deriving it made this host-dependent
/// and cost a red CI run: `Uri.file('C:/tmp/fw.tgz')` is absolute on Windows
/// and *relative* on Linux, a relative file URI carries no scheme, and
/// `PlatformFile.path` answers null for any scheme but `file:` - so a fixture
/// that named a file locally named nothing on the runner. Handing the string
/// back untouched is also what the plugin does with what the platform sent.
///
/// `AndroidPlatformFile` from `android_file_picker` would also do, and would
/// read bytes for real.
final class StubPickedFile extends PlatformFile {
  StubPickedFile({required this.path, required this.name});

  /// A file the platform returned without a usable path.
  ///
  /// No platform the app ships on answers a single pick like this. The pages
  /// check for it all the same.
  StubPickedFile.unusable({required this.name}) : path = null;

  @override
  final String? path;

  @override
  final String name;

  @override
  Uri get uri => throw UnsupportedError('a stub picked file has no uri');

  /// Typed by override inference, so that naming `XFile` does not make
  /// `cross_file` a direct dependency of a test.
  @override
  get xFile => throw UnsupportedError('a stub picked file has no XFile');

  @override
  int? lengthSync() => throw UnsupportedError('a stub has no length');

  @override
  Future<int?> length() => throw UnsupportedError('a stub has no length');

  @override
  Future<Uint8List> readAsBytes() =>
      throw UnsupportedError('a stub picked file has no bytes');

  @override
  Stream<Uint8List> readAsByteStream() =>
      throw UnsupportedError('a stub picked file has no bytes');
}

/// A stand-in for the plugin, as the code under test sees it.
///
/// Set on `FilePickerPlatform.instance` and not put back: a test that installs
/// a picker does so before it pumps, and the next test installs its own.
///
/// One class for every method and every answer, because the fakes this
/// replaced differed by one value each: a folder, some files, or a throw.
/// `saveFile`'s saved location joined them later.
class StubFilePicker extends FilePickerPlatform {
  StubFilePicker({
    this.folder,
    this.files = const [],
    this.saved,
    this.failure,
    this.gate,
  });

  /// What `getDirectoryPath` answers.
  final String? folder;

  /// What `pickFiles` answers, and whose first entry `pickFile` answers.
  ///
  /// An empty list is a cancelled pick, or on Linux one the portal failed.
  final List<PlatformFile> files;

  /// What `saveFile` answers: where the file went, or null for a cancel.
  final Uri? saved;

  /// What the last `saveFile` was asked to write.
  Uint8List? savedBytes;

  /// Thrown by whichever method is called, in place of answering.
  final Object? failure;

  /// Held before answering, which is a system dialog still on screen.
  ///
  /// Build it outside `testWidgets`' `FakeAsync` zone when the test completes
  /// it from the body, or the continuation lands after the body has run.
  final Completer<void>? gate;

  /// How many times one of the four methods below was called.
  int calls = 0;

  /// The title the last `getDirectoryPath` was given, which the desktop path
  /// has to forward and the mobile one drops.
  String? title;

  /// The folder the last picker was told to open in, whichever of the four.
  String? initial;

  /// Counts the call and keeps its [from], waits out [gate] and throws
  /// [failure], then answers [value].
  ///
  /// The four overrides below differ by little else; without this the next
  /// thing added to the sequence - [initial] was the last - is four edits with
  /// nothing checking that they agree.
  Future<T> _answer<T>(T value, {required String? from}) async {
    calls++;
    initial = from;
    if (gate != null) await gate!.future;
    if (failure != null) throw failure!;
    return value;
  }

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) {
    title = dialogTitle;
    return _answer(folder, from: initialDirectory);
  }

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) => _answer(files, from: initialDirectory);

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) => _answer(files.isEmpty ? null : files.first, from: initialDirectory);

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    List<String>? allowedExtensions,
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) {
    savedBytes = bytes;
    return _answer(saved, from: initialDirectory);
  }
}
