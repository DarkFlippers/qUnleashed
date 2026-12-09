import 'dart:async';
import 'dart:io' as io;

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:protobuf/protobuf.dart' show GeneratedMessage;
import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/devices/firmware/installer.dart';
import 'package:qunleashed/pages/devices/firmware/source.dart';
import 'package:qunleashed/pages/devices/firmware/update_state.dart';
import 'package:qunleashed/services/flipper_activity.dart';

import 'kept_lines.dart';
import 'sentry_capture.dart';

/// Flashing a firmware, which is the one thing in this app where getting it
/// wrong bricks a device.
///
/// It had no tests. The client's API is extensions over `callRpcFrames` and
/// `callRpcFramesMulti` (see CLAUDE.md), so the fake sits there and reads the
/// protobuf request to decide what it is being asked - which is also what lets
/// it record the upload order.
///
/// What happens after `runUpdate` is decided by
/// `bindCurrentSession().device`, and until dart-flipperlib#6 the only binding
/// a fake could build named no device - so both outcomes collapsed into one
/// and the cases for them were left out rather than left green and empty.
/// `FlipperSessionBinding.to` is what opened them.
///
/// The wait itself is still not here: it is `LinkService.awaitUsbReturn`,
/// reached through the singleton rather than passed in, and it has its own
/// file. What is asserted is which side of it each link ends up on.
class FakeFlashClient implements FlipperClient {
  FakeFlashClient({this.connected = true, this.bound});

  bool connected;

  /// The device the install binds, which is what decides whether it waits for
  /// the Flipper to come back afterwards.
  FlipperDevice? bound;

  /// md5 the device reports per path. Absent means the file is not there,
  /// which the Flipper answers with `ERROR_STORAGE_NOT_EXIST`.
  final Map<String, String> remote = {};

  /// Raised instead of answering any md5 check, when set: the check itself
  /// failing, as opposed to the file not being there.
  Object? md5Throws;

  /// Raised instead of taking any write, when set.
  Object? writeThrows;

  /// How long each md5 check and each write takes to be answered.
  Duration md5Takes = Duration.zero;
  Duration writeTakes = Duration.zero;

  /// Paths written, in order.
  final uploaded = <String>[];

  /// Raised instead of making a directory, when set. Two of them are not
  /// the same thing: "it is already there" is the ordinary case, and a
  /// read-only /ext or a card that is not in the slot is not.
  Object? mkdirThrows;

  /// Directories made, in order.
  final made = <String>[];

  /// Set when `runUpdate` is called, with the manifest it was given.
  String? started;

  @override
  bool get isConnected => connected;

  @override
  FlipperSessionBinding bindCurrentSession() => bound == null
      ? const FlipperSessionBinding.unbound()
      : FlipperSessionBinding.to(bound!);

  /// Runs the body without a session, which is what an unbound binding does.
  @override
  Future<T> runTask<T>(
    FlipperRequestPriority priority,
    Future<T> Function() body,
  ) => body();

  @override
  Future<List<Main>> callRpcFrames(
    Main request, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
    void Function()? onSent,
    bool retainFrames = true,
    bool interleavable = false,
    bool pipelined = true,
  }) async {
    if (request.hasStorageMkdirRequest()) {
      if (mkdirThrows != null) throw mkdirThrows!;
      made.add(request.storageMkdirRequest.path);
      return const [];
    }
    if (request.hasStorageMd5sumRequest()) {
      await Future<void>.delayed(md5Takes);
      if (md5Throws != null) throw md5Throws!;
      final md5 = remote[request.storageMd5sumRequest.path];
      if (md5 == null) {
        throw FlipperRpcStorageNotExistException(
          Main(commandStatus: CommandStatus.ERROR_STORAGE_NOT_EXIST),
        );
      }
      return [Main(storageMd5sumResponse: Md5sumResponse(md5sum: md5))];
    }
    if (request.hasSystemUpdateRequest()) {
      started = request.systemUpdateRequest.updateManifest;
    }
    return const [];
  }

  /// `callRpc` is a method on the client rather than an extension, so unlike
  /// the storage and system API it does not route through `callRpcFrames` by
  /// itself. Picking the items out of the frames is all the real one adds.
  @override
  Future<FlipperRpcBatch<T>> callRpc<T extends GeneratedMessage>(
    Main request,
    T? Function(Main frame) pick, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
  }) async {
    final frames = await callRpcFrames(request, timeout: timeout);
    return FlipperRpcBatch<T>(
      commandId: 0,
      request: request,
      frames: frames,
      items: [for (final frame in frames) ?pick(frame)],
    );
  }

  /// The reboot at the end of `runUpdate` tears the link down.
  @override
  Future<void> disconnect() async {}

  /// A refused write is the Flipper's answer, not a link that dropped, so the
  /// upload does not wait for a session to come back.
  @override
  bool isLinkDropError(Object e) => false;

  /// Every chunked write arrives here. The first frame carries the path.
  @override
  Future<List<Main>> callRpcFramesMulti(
    Future<void> Function(Future<void> Function(Main frame) sendFrame) body, {
    Duration timeout = const Duration(seconds: 60),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
  }) async {
    if (writeThrows != null) throw writeThrows!;
    await Future<void>.delayed(writeTakes);
    await body((frame) async {
      if (frame.hasStorageWriteRequest()) {
        final path = frame.storageWriteRequest.path;
        if (path.isNotEmpty) uploaded.add(path);
      }
    });
    return const [];
  }

  /// `transport` answers null rather than throwing: `storageWriteChunked`
  /// reads it to pick a chunk size and to decide whether to pace its pings,
  /// and `Transport` is not part of the package's public surface, so it
  /// cannot be declared here. Everything else still fails loudly.
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      invocation.memberName == #transport
      ? null
      : super.noSuchMethod(invocation);
}

class _Discovered implements DiscoveredDevice {
  const _Discovered(this.id, this.transport);

  @override
  final String id;

  @override
  String get name => id;

  @override
  final DeviceTransport transport;
}

FlipperDevice device(FlipperLink link) => FlipperDevice(
  id: 'A',
  name: 'A',
  link: link,
  source: _Discovered(
    'A',
    link == FlipperLink.usb ? DeviceTransport.usb : DeviceTransport.ble,
  ),
);

/// A source that hands back an archive already on disk.
class _LocalArchive implements FirmwareSource {
  _LocalArchive(this.path);

  final String path;

  @override
  bool get isRemote => false;

  @override
  Future<String> resolveArchive(
    String tmpDir,
    void Function(double progress) onProgress,
  ) async => path;
}

/// Writes a `.tgz` of `root/<name>` entries and returns its path.
String archiveOf(Map<String, String> files, {String root = 'f7-update-1.0'}) {
  final dir = io.Directory.systemTemp.createTempSync('flash_test');
  addTearDown(() => dir.deleteSync(recursive: true));

  final archive = Archive();
  files.forEach((name, content) {
    final bytes = utf8Bytes(content);
    archive.addFile(ArchiveFile('$root/$name', bytes.length, bytes));
  });

  final tar = TarEncoder().encode(archive);
  final path = '${dir.path}${io.Platform.pathSeparator}update.tgz';
  io.File(path).writeAsBytesSync(GZipEncoder().encode(tar));
  return path;
}

List<int> utf8Bytes(String s) => s.codeUnits;

String md5Of(String content) => md5.convert(utf8Bytes(content)).toString();

void main() {
  setUp(recordKeptLines);

  late FakeFlashClient client;
  late List<UpdateState> states;

  setUp(() {
    client = FakeFlashClient();
    states = [];
  });

  Future<UpdateState> flash(String archivePath) => FirmwareInstaller.install(
    source: _LocalArchive(archivePath),
    client: client,
    onState: states.add,
  );

  /// Polls until [ready], or gives up after five seconds.
  Future<void> waitFor(bool Function() ready) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!ready() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  String? errorText() =>
      states.whereType<UpdateError>().map((e) => e.message).firstOrNull;

  // What install() hands back, as opposed to what it publishes. The two said
  // the same before this, and the caller read the published one - which was
  // safe only while UpdateWaitingForReconnect happened to be the last thing
  // emitted. #132.
  group('the outcome the caller is given', () {
    final files = {'update.fuf': 'manifest', 'flipper.bin': 'image'};

    test('is the same object the last state was published as', () async {
      final outcome = await flash(archiveOf(files));

      expect(outcome, same(states.last));
    });

    test('says it finished when it did', () async {
      expect(await flash(archiveOf(files)), isA<UpdateDone>());
    });

    test('says what went wrong when nothing was in the archive', () async {
      final outcome = await flash(archiveOf(const {}));

      expect(outcome, isA<UpdateError>());
      expect((outcome as UpdateError).message, isNotEmpty);
    });

    test('says what went wrong when there is no manifest', () async {
      expect(
        await flash(archiveOf(const {'flipper.bin': 'image'})),
        isA<UpdateError>(),
      );
    });

    // Not covered here: the USB path, whose outcome only exists once the cable
    // comes back. The case for it is further down - "a USB install says it is
    // installing, and does not finish" - where the flash is left running
    // rather than awaited, because awaiting it enters `LinkService`'s real
    // wait for a device no test has. That wait has **no deadline** - a
    // firmware install can run for half an hour, and the cable coming back is
    // the only honest signal that it is over - so a test that awaited it would
    // hang rather than fail. `link_recovery_test.dart` is where it is covered,
    // against a fake whose sessions a test drives.
  });

  test(
    'an archive with nothing in it is an error, not an empty install',
    () async {
      await flash(archiveOf(const {}));

      expect(errorText(), isNotNull);
      expect(client.made, isEmpty, reason: 'nothing was sent to the device');
      expect(client.started, isNull);
    },
  );

  // Without update.fuf the Flipper has nothing to install from. Starting the
  // update anyway is what leaves a device with half a firmware and a reboot.
  test('an archive with no manifest never starts an update', () async {
    await flash(archiveOf(const {'flipper.bin': 'image'}));

    expect(errorText(), isNotNull);
    expect(client.started, isNull);
    expect(
      client.uploaded,
      contains('/ext/update/f7-update-1.0/flipper.bin'),
      reason: 'the files still went up; it is the start that is refused',
    );
  });

  group('a complete archive', () {
    final files = {'update.fuf': 'manifest', 'flipper.bin': 'image'};

    test('makes the update directory before it writes into it', () async {
      await flash(archiveOf(files));

      expect(client.made, ['/ext/update', '/ext/update/f7-update-1.0']);
    });

    // A directory that is already there is the ordinary case on every
    // install after the first, and saying so every time would be noise.
    test('says nothing when the directory is already there', () async {
      clearKeptLines();
      final base = keptLines.length;
      client.mkdirThrows = StateError('ERROR_STORAGE_EXIST');

      await flash(archiveOf(files));

      expect(
        keptLines.skip(base).where((l) => l.contains('could not create')),
        isEmpty,
      );
    });

    // Everything else is a reason the upload two steps later fails with a
    // confusing write error, and the two were indistinguishable. #119.
    test('says so when the card will not take a directory', () async {
      clearKeptLines();
      final base = keptLines.length;
      client.mkdirThrows = StateError('ERROR_STORAGE_NOT_READY');

      await flash(archiveOf(files));

      final said = keptLines
          .skip(base)
          .where((l) => l.contains('could not create'));
      expect(said, hasLength(2), reason: 'one per directory it tried');
      expect(said.first, contains('ERROR_STORAGE_NOT_READY'));
    });

    test('names the directory it could not make', () async {
      clearKeptLines();
      final base = keptLines.length;
      client.mkdirThrows = StateError('ERROR_STORAGE_NOT_READY');

      await flash(archiveOf(files));

      expect(
        keptLines.skip(base).where((l) => l.contains('/ext/update')),
        isNotEmpty,
      );
    });

    test(
      'uploads every file and starts the update from the manifest',
      () async {
        await flash(archiveOf(files));

        expect(client.uploaded, [
          '/ext/update/f7-update-1.0/update.fuf',
          '/ext/update/f7-update-1.0/flipper.bin',
        ]);
        expect(client.started, '/ext/update/f7-update-1.0/update.fuf');
      },
    );

    // A retried install over a slow link is the reason this exists: the files
    // already there are the expensive part, and re-sending them is minutes.
    test('keeps a file the device already has', () async {
      client.remote['/ext/update/f7-update-1.0/flipper.bin'] = md5Of('image');

      await flash(archiveOf(files));

      expect(client.uploaded, ['/ext/update/f7-update-1.0/update.fuf']);
      expect(client.started, isNotNull);
    });

    // Same name, different content. Trusting the name would flash the old
    // image and report success.
    test('replaces one whose contents have changed', () async {
      client.remote['/ext/update/f7-update-1.0/flipper.bin'] = md5Of(
        'a different image',
      );

      await flash(archiveOf(files));

      expect(
        client.uploaded,
        contains('/ext/update/f7-update-1.0/flipper.bin'),
      );
    });

    test('reports each file as it verifies it', () async {
      await flash(archiveOf(files));

      final verifying = states.whereType<UpdateVerifying>().toList();
      expect(verifying.map((s) => s.fileIndex), [1, 2]);
      expect(verifying.every((s) => s.fileCount == 2), isTrue);
    });

    // A build the Flipper already holds - reinstalled, switched back to, or
    // retried - uploads nothing, and the start says so for the button to pass
    // on. #614.
    test('says the build was already there when every file matched', () async {
      client.remote['/ext/update/f7-update-1.0/update.fuf'] = md5Of('manifest');
      client.remote['/ext/update/f7-update-1.0/flipper.bin'] = md5Of('image');

      await flash(archiveOf(files));

      expect(client.uploaded, isEmpty);
      expect(client.started, isNotNull);
      expect(
        states.whereType<UpdateStarting>().single.alreadyOnFlipper,
        isTrue,
      );
    });

    test('does not say so when one file had to go up', () async {
      client.remote['/ext/update/f7-update-1.0/flipper.bin'] = md5Of('image');

      await flash(archiveOf(files));

      expect(client.uploaded, ['/ext/update/f7-update-1.0/update.fuf']);
      expect(
        states.whereType<UpdateStarting>().single.alreadyOnFlipper,
        isFalse,
      );
    });

    // What #614 set out to measure: how much of a build a reinstall actually
    // sends, over which link, and how long asking for the md5s took.
    test('notes on its span how many files went up, of how many', () async {
      final sent = await captureTransactions();
      client
        ..bound = device(FlipperLink.ble)
        ..remote['/ext/update/f7-update-1.0/flipper.bin'] = md5Of('image');

      await flash(archiveOf(files));

      final data = sent.single.data;
      expect(data['files'], 2);
      expect(data['uploaded'], 1);
      expect(data['link'], 'ble');
      expect(
        data.containsKey('md5_failed'),
        isFalse,
        reason: 'a file that is not there yet is not a check that failed',
      );
    });

    // The time the checks took, and not the uploads between them: the number
    // that says whether a reinstall is worth the wait.
    test('times the md5 checks, and not the uploads', () async {
      final sent = await captureTransactions();
      client
        ..md5Takes = const Duration(milliseconds: 40)
        ..writeTakes = const Duration(milliseconds: 400)
        ..remote['/ext/update/f7-update-1.0/flipper.bin'] = md5Of('image');

      await flash(archiveOf(files));

      final md5Ms = sent.single.data['md5_ms'] as int;
      expect(md5Ms, greaterThanOrEqualTo(80), reason: 'two checks of 40 ms');
      expect(md5Ms, lessThan(400), reason: 'the upload is not in it');
    });

    // Otherwise a check that timed out reads in md5_ms as one that was slow.
    test('counts an md5 check that failed, and uploads the file', () async {
      final sent = await captureTransactions();
      client.md5Throws = TimeoutException('md5');

      await flash(archiveOf(files));

      expect(client.uploaded, hasLength(2));
      expect(sent.single.data['md5_failed'], 2);
    });

    test('still says how far it got when an upload fails', () async {
      final sent = await captureTransactions();
      client.writeThrows = StateError('ERROR_STORAGE_FULL');

      await flash(archiveOf(files));

      expect(errorText(), isNotNull);
      expect(
        sent.single.data['uploaded'],
        0,
        reason: 'the one it set out to send did not go up',
      );
      expect(sent.single.data['md5_ms'], isA<int>());
    });
  });

  group('after the update has been told to start', () {
    final files = {'update.fuf': 'manifest'};

    // Over BLE the radio comes back whenever the install is done and only the
    // user knows when to reach for it, so the app stops here.
    test('a BLE install is done, and waits for nothing', () async {
      client.bound = device(FlipperLink.ble);

      await flash(archiveOf(files));

      expect(states.last, isA<UpdateDone>());
    });

    // Over USB the port coming back is the signal, so the install is not over
    // until it does. The wait is `LinkService.awaitUsbReturn`; what matters
    // here is that this is the link that enters it.
    test('a USB install says it is installing, and does not finish', () async {
      client.bound = device(FlipperLink.usb);
      var finished = false;

      unawaited(flash(archiveOf(files)).then((_) => finished = true));
      // Waited for rather than slept past: the flash does real work - gzip,
      // md5, the writes - and a fixed delay is either flaky or slow.
      await waitFor(() => states.any((s) => s is UpdateInstalling));

      expect(states.last, isA<UpdateInstalling>());
      expect(
        finished,
        isFalse,
        reason: 'it is waiting on the port coming back',
      );
    });

    // Nothing bound at all - no session when the update went out. There is no
    // device to wait for, so waiting would be waiting on nothing.
    test('an install that bound no device is done', () async {
      await flash(archiveOf(files));

      expect(states.last, isA<UpdateDone>());
    });
  });

  // The app's own update closes the app, so it asks first while a firmware is
  // going on (#549). Read at every state the install publishes - each one is
  // from inside it - because a count read only once it has ended is empty with
  // the counting gone too.
  group('an install, to the app update that would stop it', () {
    /// What was counted as running at each state, in the order published.
    Future<List<List<FlipperWork>>> flashCounting(String archivePath) async {
      final during = <List<FlipperWork>>[];
      await FirmwareInstaller.install(
        source: _LocalArchive(archivePath),
        client: client,
        onState: (state) {
          states.add(state);
          during.add(client.activity.running);
        },
      );
      return during;
    }

    test('counts as a firmware update while it runs', () async {
      final during = await flashCounting(
        archiveOf({'update.fuf': 'manifest', 'flipper.bin': 'image'}),
      );

      expect(states.whereType<UpdateUploading>(), isNotEmpty);
      expect(states.last, isA<UpdateDone>());
      expect(during, everyElement([FlipperWork.firmwareUpdate]));
      expect(client.activity.running, isEmpty);
    });

    test('stops counting once a failed one has ended', () async {
      final during = await flashCounting(
        archiveOf(const {'flipper.bin': 'image'}),
      );

      expect(states.last, isA<UpdateError>());
      expect(during, isNotEmpty);
      expect(during, everyElement([FlipperWork.firmwareUpdate]));
      expect(client.activity.running, isEmpty);
    });
  });
}
