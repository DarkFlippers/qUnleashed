import 'dart:async';
import 'dart:io' as io;

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:protobuf/protobuf.dart' show GeneratedMessage;
import 'package:flipperlib/flipperlib.dart' hide DateTime;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/devices/firmware/directory.dart';
import 'package:qunleashed/pages/devices/firmware/installer.dart';
import 'package:qunleashed/pages/devices/firmware/source.dart';
import 'package:qunleashed/pages/devices/firmware/update_state.dart';
import 'package:qunleashed/services/flipper_activity.dart';
import 'package:qunleashed/services/http/app_http.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:sentry_flutter/sentry_flutter.dart' show SentryTransaction;

import 'fake_device.dart';
import 'firmware_fixture.dart' show channelJson, feed, unleashed, versionJson;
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

  /// What the files on the device hold, per path. Absent means the file is not
  /// there, which the Flipper answers with `ERROR_STORAGE_NOT_EXIST`.
  final Map<String, String> remote = {};

  /// The folders on the device.
  final folders = <String>{};

  /// Every question, answered or not, in order: `stat /ext/update`.
  final asked = <String>[];

  /// Raised instead of an answer, per question in the form [asked] has, one
  /// for each time it is asked. Null is an answer, and so is all after the
  /// last.
  final raises = <String, List<Object?>>{};

  /// The limit each md5 was given.
  final md5Limits = <Duration>[];

  /// Whether the Flipper is back, for each time the install waits for it.
  final returns = <bool>[];

  /// Raised instead of taking any write, when set.
  Object? writeThrows;

  /// How many writes wait behind another and run out of time unsent.
  int writesUnsent = 0;

  /// How many writes lose their link after their first frame, before one goes
  /// through.
  int writeDrops = 0;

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

  /// Raised instead of accepting the update, when set.
  Object? updateThrows;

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
    final question = switch (request.whichContent()) {
      Main_Content.storageStatRequest =>
        'stat ${request.storageStatRequest.path}',
      Main_Content.storageMd5sumRequest =>
        'md5 ${request.storageMd5sumRequest.path}',
      Main_Content.storageMkdirRequest =>
        'mkdir ${request.storageMkdirRequest.path}',
      Main_Content.systemUpdateRequest => 'update',
      final other => other.name,
    };
    asked.add(question);
    final errors = raises[question];
    if (errors != null && errors.isNotEmpty) {
      final error = errors.removeAt(0);
      if (error != null) throw error;
    }
    if (request.hasStorageMkdirRequest()) {
      if (mkdirThrows != null) throw mkdirThrows!;
      final path = request.storageMkdirRequest.path;
      if (!folders.add(path)) {
        throw FlipperRpcStorageExistException(
          Main(commandStatus: CommandStatus.ERROR_STORAGE_EXIST),
        );
      }
      made.add(path);
      return const [];
    }
    if (request.hasStorageStatRequest()) {
      final path = request.storageStatRequest.path;
      final size = folders.contains(path) ? 0 : _read(path).length;
      return [
        Main(
          storageStatResponse: StatResponse(file: File(size: size)),
        ),
      ];
    }
    if (request.hasStorageMd5sumRequest()) {
      md5Limits.add(timeout);
      await Future<void>.delayed(md5Takes);
      final md5 = md5Of(_read(request.storageMd5sumRequest.path));
      return [Main(storageMd5sumResponse: Md5sumResponse(md5sum: md5))];
    }
    if (request.hasSystemUpdateRequest()) {
      started = request.systemUpdateRequest.updateManifest;
      if (updateThrows != null) throw updateThrows!;
    }
    return const [];
  }

  String _read(String path) => remote[path] ?? (throw _notThere);

  static final _notThere = FlipperRpcStorageNotExistException(
    Main(commandStatus: CommandStatus.ERROR_STORAGE_NOT_EXIST),
  );

  @override
  Duration get reconnectTimeout => const Duration(seconds: 90);

  @override
  Future<bool> waitForRpcSession(Duration timeout) async => returns.removeAt(0);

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

  /// The real one, so that a test cannot call something a lost link that
  /// flipperlib would not.
  @override
  bool isLinkDropError(Object e) => _real.isLinkDropError(e);
  final _real = FlipperClient();

  /// Every chunked write arrives here. The first frame carries the path.
  @override
  Future<List<Main>> callRpcFramesMulti(
    Future<void> Function(Future<void> Function(Main frame) sendFrame) body, {
    Duration timeout = const Duration(seconds: 60),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
  }) async {
    if (writeThrows != null) throw writeThrows!;
    if (writesUnsent > 0) {
      writesUnsent--;
      throw FlipperUnsentTimeoutException('queued');
    }
    await Future<void>.delayed(writeTakes);
    final drops = writeDrops > 0;
    if (drops) writeDrops--;
    var frames = 0;
    await body((frame) async {
      if (drops && ++frames > 1) throw StateError('BLE transport closed');
      if (frame.hasStorageWriteRequest()) {
        final path = frame.storageWriteRequest.path;
        if (!folders.contains(path.substring(0, path.lastIndexOf('/')))) {
          throw _notThere;
        }
        uploaded.add(path);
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

/// A source that hands back an archive already on disk - as one the user
/// picked, or as one fetched from the update feed when [isRemote].
class _LocalArchive implements FirmwareSource {
  _LocalArchive(this.path, {this.isRemote = false, this.meanwhile});

  final String path;

  /// What else happens while the archive is being fetched.
  final void Function()? meanwhile;

  @override
  final bool isRemote;

  @override
  Future<String> resolveArchive(
    String tmpDir,
    void Function(double progress) onProgress,
  ) async {
    meanwhile?.call();
    return path;
  }
}

/// Writes a `.tgz` of `f7-update-1.0/<name>` entries and returns its path.
String archiveOf(Map<String, String> files) =>
    fileOf('update.tgz', GZipEncoder().encode(tarOf(files)));

/// Writes [bytes] to a file called [name] and returns its path.
String fileOf(String name, List<int> bytes) {
  final dir = io.Directory.systemTemp.createTempSync('flash_test');
  addTearDown(() => dir.deleteSync(recursive: true));
  final path = '${dir.path}${io.Platform.pathSeparator}$name';
  io.File(path).writeAsBytesSync(bytes);
  return path;
}

/// A tar of `f7-update-1.0/<name>` entries.
List<int> tarOf(Map<String, String> files) {
  final archive = Archive();
  files.forEach((name, content) {
    final bytes = utf8Bytes(content);
    archive.addFile(ArchiveFile('f7-update-1.0/$name', bytes.length, bytes));
  });
  return TarEncoder().encode(archive);
}

List<int> utf8Bytes(String s) => s.codeUnits;

final notReady = FlipperRpcStorageNotReadyException(
  Main(commandStatus: CommandStatus.ERROR_STORAGE_NOT_READY),
);

String md5Of(String content) => md5.convert(utf8Bytes(content)).toString();

void main() {
  setUp(recordKeptLines);

  late FakeFlashClient client;
  late List<UpdateState> states;

  setUp(() {
    client = FakeFlashClient();
    states = [];
  });

  Future<UpdateState> flash(String archivePath, {bool fromFeed = false}) =>
      FirmwareInstaller.install(
        source: _LocalArchive(archivePath, isRemote: fromFeed),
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

  // The file dialog offers `.tar`, and Safari on a Mac makes one of a
  // downloaded `.tgz`. Each of them used to fail in the gzip decoder. #734.
  group('a firmware file that is not a .tgz', () {
    const files = {'update.fuf': 'manifest', 'flipper.bin': 'image'};

    test('installs from a plain .tar', () async {
      final outcome = await flash(fileOf('update.tar', tarOf(files)));

      expect(outcome, isA<UpdateDone>());
      expect(client.uploaded, [
        '/ext/update/f7-update-1.0/update.fuf',
        '/ext/update/f7-update-1.0/flipper.bin',
      ]);
      expect(client.started, '/ext/update/f7-update-1.0/update.fuf');
    });

    test('goes by the content, not by the name', () async {
      final tar = tarOf(files);

      expect(await flash(fileOf('update.tgz', tar)), isA<UpdateDone>());
      expect(
        await flash(fileOf('update.tar', GZipEncoder().encode(tar))),
        isA<UpdateDone>(),
      );
    });

    final page = utf8Bytes('<html><a href="/fw/a.tgz">x</a>\n' * 100);
    for (final (what, bytes) in [
      ('a web page', page),
      ('a web page in a gzip', GZipEncoder().encode(page)),
      // Has digits where a tar has its checksum, but not the right ones.
      ('a list of paths', utf8Bytes('fw/01234567\n' * 100)),
    ]) {
      test('writes nothing to the Flipper for $what, and says so', () async {
        expect(await flash(fileOf('update.tar', bytes)), isA<UpdateError>());

        expect(client.made, isEmpty);
        expect(client.uploaded, isEmpty);
        expect(
          keptLines.single,
          startsWith('[error] [FirmwareInstaller] update failed: '),
        );
      });
    }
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
      client.folders.addAll(['/ext/update', '/ext/update/f7-update-1.0']);

      await flash(archiveOf(files));

      expect(
        keptLines.skip(base).where((l) => l.contains('could not create')),
        isEmpty,
      );
      expect(client.asked, contains('mkdir /ext/update/f7-update-1.0'));
      expect(client.started, isNotNull);
    });

    // Everything else is a reason the upload two steps later fails with a
    // confusing write error, and the two were indistinguishable. #119.
    test('says so when the card will not take a directory', () async {
      clearKeptLines();
      final base = keptLines.length;
      client.mkdirThrows = notReady;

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
      client.mkdirThrows = notReady;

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
      client.remote['/ext/update/f7-update-1.0/flipper.bin'] = 'image';

      await flash(archiveOf(files));

      expect(client.uploaded, ['/ext/update/f7-update-1.0/update.fuf']);
      expect(client.started, isNotNull);
    });

    // Same name, different content. Trusting the name would flash the old
    // image and report success.
    test('replaces one whose contents have changed', () async {
      client.remote['/ext/update/f7-update-1.0/flipper.bin'] = 'imago';

      await flash(archiveOf(files));

      expect(
        client.uploaded,
        contains('/ext/update/f7-update-1.0/flipper.bin'),
      );
      expect(client.md5Limits, isNotEmpty, reason: 'the sizes are the same');
    });

    // What an upload that broke off leaves behind. The Flipper answers nothing
    // else while it computes the md5 of a big one. #751.
    test('does not ask for the md5 of a file of another size', () async {
      client.remote['/ext/update/f7-update-1.0/flipper.bin'] = 'ima';

      await flash(archiveOf(files));

      expect(client.md5Limits, isEmpty);
      expect(client.uploaded, hasLength(2));
    });

    // A minute for any file was not enough for a build's resources on some
    // Flippers.
    test('gives a big file longer to be read than a small one', () async {
      final big = 'x' * (4 * 1024 * 1024);
      client
        ..remote['/ext/update/f7-update-1.0/update.fuf'] = 'manifest'
        ..remote['/ext/update/f7-update-1.0/resources.ths'] = big;

      await flash(archiveOf({'update.fuf': 'manifest', 'resources.ths': big}));

      expect(client.uploaded, isEmpty);
      expect(client.md5Limits, [
        const Duration(seconds: 30),
        const Duration(seconds: 30 + 64),
      ]);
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
      client.remote['/ext/update/f7-update-1.0/update.fuf'] = 'manifest';
      client.remote['/ext/update/f7-update-1.0/flipper.bin'] = 'image';

      await flash(archiveOf(files));

      expect(client.uploaded, isEmpty);
      expect(client.started, isNotNull);
      expect(
        states.whereType<UpdateStarting>().single.alreadyOnFlipper,
        isTrue,
      );
    });

    test('does not say so when one file had to go up', () async {
      client.remote['/ext/update/f7-update-1.0/flipper.bin'] = 'image';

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
        ..bound = ble('A')
        ..remote['/ext/update/f7-update-1.0/flipper.bin'] = 'image';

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
        ..remote['/ext/update/f7-update-1.0/flipper.bin'] = 'image';

      await flash(archiveOf(files));

      final md5Ms = sent.single.data['md5_ms'] as int;
      expect(md5Ms, greaterThanOrEqualTo(40), reason: 'one check of 40 ms');
      expect(md5Ms, lessThan(400), reason: 'the upload is not in it');
    });

    group('when a question fails', () {
      const image = '/ext/update/f7-update-1.0/flipper.bin';
      final silence = List.filled(9, TimeoutException('no answer'));
      final drop = StateError('Disconnected: BLE disconnected');

      setUp(() => client.remote[image] = 'image');

      int timesAsked(String question) =>
          client.asked.where((asked) => asked == question).length;

      // Otherwise a check that failed reads in md5_ms as one that was slow.
      test('an md5 the Flipper cannot give is counted, and the file goes '
          'up', () async {
        final sent = await captureTransactions();
        client.raises['md5 $image'] = [
          FlipperRpcStorageInternalException(
            Main(commandStatus: CommandStatus.ERROR_STORAGE_INTERNAL),
          ),
        ];

        await flash(archiveOf(files));

        expect(client.uploaded, contains(image));
        expect(client.started, isNotNull);
        expect(sent.single.data['md5_failed'], 1);
      });

      // An answer can get lost on a link that is up, and the Flipper is then
      // free to take the file.
      test('uploads the file when only the answer was lost', () async {
        final sent = await captureTransactions();
        client.raises['md5 $image'] = [TimeoutException('md5')];

        await flash(archiveOf(files));

        expect(timesAsked('stat $image'), 2, reason: 'to see that it answers');
        expect(client.uploaded, contains(image));
        expect(client.started, isNotNull);
        expect(sent.single.data['md5_failed'], 1);
      });

      // It used to be sent the file all the same: 33 of the 35 installs in two
      // weeks that got here ended in an error, most as a lost connection. #751.
      test('sends nothing to a Flipper that does not answer', () async {
        final sent = await captureTransactions();
        client.raises['stat /ext/update'] = [...silence];

        await flash(archiveOf(files));

        expect(client.asked, ['stat /ext/update', 'stat /ext/update']);
        expect(client.uploaded, isEmpty);
        expect(errorText(), l10n.firmwareErrorNoAnswer);
        expect(sent.single.data['failure'], 'no-answer');
      });

      test('sends nothing when it stops answering during the check', () async {
        client
          ..remote['/ext/update/f7-update-1.0/update.fuf'] = 'manifest'
          ..raises['md5 $image'] = [TimeoutException('md5')]
          ..raises['stat $image'] = [null, ...silence];

        await flash(archiveOf(files));

        expect(timesAsked('stat $image'), 3);
        expect(client.uploaded, isEmpty);
        expect(client.started, isNull);
        expect(errorText(), l10n.firmwareErrorNoAnswer);
      });

      test('sends nothing when it stops answering at a folder', () async {
        client.raises['mkdir /ext/update/f7-update-1.0'] = [...silence];

        await flash(archiveOf(files));

        expect(client.uploaded, isEmpty);
        expect(errorText(), l10n.firmwareErrorNoAnswer);
      });

      for (final question in [
        'stat /ext/update',
        'mkdir /ext/update',
        'mkdir /ext/update/f7-update-1.0',
        'stat $image',
        'update',
      ]) {
        test('goes on when one answer to "$question" was lost', () async {
          client.raises[question] = [TimeoutException('lost')];

          await flash(archiveOf(files));

          expect(timesAsked(question), 2);
          expect(client.uploaded, isNot(contains(image)));
          expect(client.started, isNotNull);
          expect(states.last, isA<UpdateDone>());
        });
      }

      for (final question in [
        'stat /ext/update',
        'mkdir /ext/update/f7-update-1.0',
        'stat $image',
        'md5 $image',
        'update',
      ]) {
        test('asks "$question" again once the connection is back', () async {
          client
            ..raises[question] = [drop, drop]
            ..returns.addAll([true, true]);

          await flash(archiveOf(files));

          expect(client.returns, isEmpty);
          expect(client.uploaded, isNot(contains(image)));
          expect(client.started, isNotNull);
          expect(states.last, isA<UpdateDone>());
        });

        // The file manager's upload holds the link, and the question waits
        // behind it unsent. Restarting that Flipper would break the upload.
        test('waits to ask "$question" while the link is busy', () async {
          client.raises[question] = [
            for (var i = 0; i < 4; i++) FlipperUnsentTimeoutException('queued'),
          ];

          await flash(archiveOf(files));

          expect(client.raises[question], isEmpty);
          expect(client.uploaded, isNot(contains(image)));
          expect(states.last, isA<UpdateDone>());
        });
      }

      test('waits to upload while the link is busy', () async {
        client.writesUnsent = 3;

        await flash(archiveOf(files));

        expect(client.uploaded, ['/ext/update/f7-update-1.0/update.fuf']);
        expect(states.last, isA<UpdateDone>());
      });

      test('ends the install when the connection does not come back', () async {
        final sent = await captureTransactions();
        client
          ..raises['md5 $image'] = [drop]
          ..returns.add(false);

        await flash(archiveOf(files));

        expect(client.uploaded, isNot(contains(image)));
        expect(client.started, isNull);
        expect(errorText(), l10n.firmwareErrorLinkLost);
        expect(sent.single.data['failure'], 'link-lost');
      });

      for (final cause in ['usb removed', 'Serial write failed: gone']) {
        test('says what to do when it ended with "$cause"', () async {
          client
            ..raises['stat $image'] = [StateError('Disconnected: $cause')]
            ..returns.add(false);

          await flash(archiveOf(files));

          expect(errorText(), l10n.firmwareErrorLinkLost);
        });
      }

      test('ends the install when the connection keeps dropping', () async {
        client
          ..raises['md5 $image'] = List.filled(9, drop, growable: true)
          ..returns.addAll(List.filled(9, true));

        await flash(archiveOf(files));

        expect(client.started, isNull);
        expect(client.returns, hasLength(6), reason: 'waited three times');
      });

      // It ran as a recovery, and looked for a Flipper in DFU mode. #751.
      test('a connection that drops during the download is waited '
          'for', () async {
        final sent = await captureTransactions();
        client
          ..raises['stat /ext/update'] = [StateError('No active transport')]
          ..returns.add(true);

        final outcome = await FirmwareInstaller.install(
          source: _LocalArchive(
            archiveOf(files),
            meanwhile: () => client.connected = false,
          ),
          client: client,
          onState: states.add,
        );

        expect(outcome, isA<UpdateDone>());
        expect(client.started, isNotNull);
        expect(sent.single.data, isNot(contains('recovery')));
      });
    });

    // One restart was all an upload had, so the second drop ended the install.
    // Half an hour over Bluetooth is long enough for more than one. #750.
    test('goes on after more than one lost connection in a file', () async {
      final sent = await captureTransactions();
      client
        ..writeDrops = 3
        ..returns.addAll([true, true, true]);

      await flash(archiveOf({'update.fuf': 'x' * 4096}));

      expect(client.returns, isEmpty, reason: 'waited for it three times');
      expect(client.started, isNotNull);
      expect(sent.single.status, 'ok');
      expect(sent.single.data['restarts'], 3);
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
      client.bound = ble('A');

      await flash(archiveOf(files));

      expect(states.last, isA<UpdateDone>());
    });

    // Over USB the port coming back is the signal, so the install is not over
    // until it does. The wait is `LinkService.awaitUsbReturn`; what matters
    // here is that this is the link that enters it.
    test('a USB install says it is installing, and does not finish', () async {
      client.bound = usb('A');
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

  // The Flipper checks the package before it stages it, and answers a refusal
  // with ERROR_INVALID_PARAMETERS and the reason beside it. The reason was
  // dropped and the user read "ERROR_INVALID_PARAMETERS=15" (#617).
  group('a Flipper that refuses the update', () {
    final files = {'update.fuf': 'manifest'};

    /// What the client raises for the answer a Flipper sends when it refuses
    /// with [code]. The update response is decoded from bytes, so a code the proto does not list ends
    /// up where it does on a device, among the unknown fields.
    Object refusal(int code) => exceptionFromResponse(
      Main(
        commandStatus: CommandStatus.ERROR_INVALID_PARAMETERS,
        systemUpdateResponse: UpdateResponse.fromBuffer([0x08, code]),
      ),
    )!;

    // Every code in the firmware's `UpdatePrepareResult`, to the sentence for
    // what the user can do about it - 1 and 11 included, though neither
    // Unleashed nor upstream `dev` returns them today.
    final said = {
      1: l10n.firmwareRefusedDamaged,
      2: l10n.firmwareRefusedDamaged,
      3: l10n.firmwareRefusedDamaged,
      4: l10n.firmwareRefusedDamaged,
      5: l10n.firmwareRefusedDamaged,
      6: l10n.firmwareRefusedSdCard,
      7: l10n.firmwareRefusedSdCard,
      8: l10n.firmwareRefusedTarget,
      9: l10n.firmwareRefusedOutdated,
      10: l10n.firmwareRefusedInternalFull,
      11: l10n.firmwareRefusedOther(11),
    };

    for (final MapEntry(key: code, value: sentence) in said.entries) {
      test('with code $code says $sentence', () async {
        client.updateThrows = refusal(code);

        final outcome = await flash(archiveOf(files));

        expect(outcome, isA<UpdateError>());
        expect(errorText(), sentence);
      });
    }

    test('names a code it has no sentence for', () async {
      client.updateThrows = refusal(42);

      await flash(archiveOf(files));

      expect(errorText(), l10n.firmwareRefusedOther(42));
      expect(errorText(), contains('42'));
    });

    // A refusal of a file the user picked is the Flipper's answer about that
    // file, not a fault here: kept for whoever reads the report, and with the
    // reason in it, but not raised as an error.
    test('keeps the reason, and does not report an error', () async {
      client.updateThrows = refusal(8);

      await flash(archiveOf(files));

      final line = keptAbout('refused').single;
      expect(line, contains('targetMismatch'));
      expect(keptLevelOf(line), KeptLevel.caught);
      expect(keptLevels, isNot(contains(KeptLevel.error)));
    });

    // Nothing was staged, so the Flipper does not reboot and its cable never
    // comes back: waiting for it would hold the button on "installing" with no
    // end.
    test('over USB, does not wait for the Flipper to come back', () async {
      client.bound = usb('A');
      client.updateThrows = refusal(10);

      final outcome = await flash(archiveOf(files))
          .timeout(const Duration(seconds: 5));

      expect(outcome, isA<UpdateError>());
      expect(states.whereType<UpdateInstalling>(), isEmpty);
    });

    // Why a feed package is raised is in the installer, beside the call.
    test('raises a refusal of a package from the feed as an error', () async {
      client.updateThrows = refusal(8);

      await flash(archiveOf(files), fromFeed: true);

      expect(errorText(), l10n.firmwareRefusedTarget);
      final line = keptAbout('refused').single;
      expect(line, contains('targetMismatch'));
      expect(keptLevelOf(line), KeptLevel.error);
    });

    // The card and the internal flash are the user's, wherever the package
    // came from.
    for (final code in [6, 7, 10]) {
      test('keeps code $code from the feed without raising it', () async {
        client.updateThrows = refusal(code);

        await flash(archiveOf(files), fromFeed: true);

        expect(keptLevelOf(keptAbout('refused').single), KeptLevel.caught);
      });
    }

    // So a failed install's span says which refusal it was, without opening
    // the log of each one.
    test('names the refusal on its span', () async {
      final sent = await captureTransactions();
      client.updateThrows = refusal(9);

      await flash(archiveOf(files));

      expect(sent.single.data['failure'], 'refused:manifestOutdated');
    });

    // A failure that is not the Flipper's refusal at all still reads as it
    // did.
    test('leaves another failure of the start as it was', () async {
      client.updateThrows = StateError('link lost');

      await flash(archiveOf(files));

      expect(errorText(), contains('link lost'));
    });
  });

  // Almost no failed install said why on its span, and the only way to a reason
  // was to read each one's log. #752.
  group('an install that failed, on its span', () {
    final files = {'update.fuf': 'manifest'};

    /// Installs [archivePath] and returns what its transaction carried.
    Future<SentryTransaction> spanOf(String archivePath) async {
      final sent = await captureTransactions();
      await flash(archivePath);
      return sent.single;
    }

    test('says that the archive was empty', () async {
      final span = await spanOf(archiveOf(const {}));

      expect(span.status, 'internal_error');
      expect(span.data['failure'], 'bad-archive');
    });

    test('says that the file is no archive', () async {
      final span = await spanOf(fileOf('update.tgz', utf8Bytes('<html>')));

      expect(span.data['failure'], 'bad-archive');
    });

    test('says that the manifest is missing', () async {
      final span = await spanOf(archiveOf(const {'flipper.bin': 'image'}));

      expect(span.data['failure'], 'bad-bundle');
    });

    test('says what ended the upload, without the text of it', () async {
      client.writeThrows = TimeoutException('/ext/update/my-own-name.bin');

      final span = await spanOf(archiveOf(files));

      expect(span.status, 'internal_error');
      expect(span.data['failure'], 'no-answer');
      expect('${span.data}', isNot(contains('my-own-name')));
    });

    for (final (moment, happens) in <(String, void Function(Object))>[
      ('during the upload', (e) => client.writeThrows = e),
      ('at the start', (e) => client.updateThrows = e),
    ]) {
      test('does not count a disconnect the user asked for $moment', () async {
        happens(StateError('Disconnected: disconnect requested'));
        client.returns.add(false);

        final span = await spanOf(archiveOf(files));

        expect(span.status, 'cancelled');
        expect(span.data['failure'], 'cancelled');
        expect(
          keptLevelOf(keptAbout('update failed').single),
          KeptLevel.caught,
        );
      });
    }

    // Made before anything is caught, so it is the one failure `install`
    // throws.
    test('names a temp directory that cannot be made', () async {
      final sent = await captureTransactions();
      final archive = archiveOf(files);
      final nowhere = io.Directory('${io.File(archive).parent.path}/gone');

      await expectLater(
        io.IOOverrides.runZoned(
          () => flash(archive),
          getSystemTempDirectory: () => nowhere,
        ),
        throwsA(isA<io.FileSystemException>()),
      );

      expect(sent.single.status, 'internal_error');
      expect(sent.single.data['failure'], 'local-file');
    });

    test('is marked as a recovery when no Flipper was connected', () async {
      client.connected = false;

      final span = await spanOf(archiveOf(files));

      expect(span.data['recovery'], true);
      expect(span.data['failure'], 'bad-bundle');
      expect(span.childSpans.single['data']['failure'], 'bad-bundle');
    });

    test('is not marked as one when it was', () async {
      final span = await spanOf(archiveOf(files));

      expect(span.status, 'ok');
      expect(span.data, isNot(contains('recovery')));
      expect(span.data, isNot(contains('failure')));
    });
  });

  // The button words these for the user and keeps them on the card, so what
  // counts as one is decided here. Against a server rather than a source that
  // throws: which failures a blocked network produces is the point. #687.
  group('a build that cannot be downloaded', () {
    final parser = UnleashedParser.instance;
    late io.HttpServer server;

    setUp(() async {
      server = await io.HttpServer.bind(io.InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        AppHttp.debugResetDeadlines();
        parser.clearCache();
        await server.close(force: true);
      });
    });

    /// Lists the release build as being on [server], under [checksum].
    void list({required String checksum}) => parser.seedCache(
      FirmwareDirectoryReader().read(
        feed([
          channelJson('release', [
            versionJson(
              'unlshd-098',
              files: [
                {
                  'url': 'http://127.0.0.1:${server.port}/fw.tgz',
                  'target': 'f7',
                  'type': 'update_tgz',
                  'sha256': checksum,
                },
              ],
            ),
          ]),
        ]),
      ),
    );

    /// Installs the release build, with [answer] as the server's reply. The
    /// default [checksum] is no file's.
    Future<UpdateState> flashFromServer(
      Future<void> Function(io.HttpResponse response) answer, {
      String? checksum,
    }) {
      list(checksum: checksum ?? '0' * 64);
      server.listen((request) => answer(request.response));
      return FirmwareInstaller.install(
        source: RemoteFirmwareSource(entry: unleashed, channelId: 'release'),
        client: client,
        onState: states.add,
      );
    }

    /// What the build in the #687 report ran into every time: the server takes
    /// the connection, answers, and then nothing more arrives.
    ///
    /// The deadline is cut here and not for the group, so that a slow machine
    /// cannot run into it with a body that does arrive.
    Future<void> stall(io.HttpResponse response) async {
      AppHttp.idleDeadline = const Duration(milliseconds: 50);
      response.contentLength = 1024;
      response.add(List.filled(16, 0));
      await response.flush();
    }

    test('names the server that went quiet, not the exception', () async {
      final outcome = await flashFromServer(stall);

      expect((outcome as UpdateDownloadFailed).host, '127.0.0.1');
      expect(client.uploaded, isEmpty);
    });

    // The user's network is an expected way to run this app; see
    // `FirmwareRepository._recordFailure`, which rules the same for the list.
    // The cause is only in this line, so it has to be all of it.
    test('keeps the cause, at warn', () async {
      await flashFromServer(stall);

      final line = keptAbout('update failed').single;
      expect(line, contains('from 127.0.0.1'));
      expect(line, contains('TimeoutException'));
      expect(line, contains('/fw.tgz'));
      expect(keptLevelOf(line), KeptLevel.warning);
    });

    test('is still a failed install on its span', () async {
      final sent = await captureTransactions();

      await flashFromServer(stall);

      expect(sent.single.status, isNot('ok'));
      expect(sent.single.data['failure'], 'download');
    });

    // A CDN refusing the region, and one that cannot reach its own server.
    for (final status in [io.HttpStatus.forbidden, io.HttpStatus.badGateway]) {
      test('counts a server that answers $status', () async {
        final outcome = await flashFromServer((response) async {
          response.statusCode = status;
          await response.close();
        });

        expect(outcome, isA<UpdateDownloadFailed>());
        // From where it was thrown, which a stall has no trace of.
        expect(keptAbout('update failed').single, contains('downloadToFile'));
      });
    }

    // Not on the server for any network, so a VPN is the wrong advice, and it
    // is ours to hear about.
    test('does not count a build that is not there', () async {
      final outcome = await flashFromServer((response) async {
        response.statusCode = io.HttpStatus.notFound;
        await response.close();
      });

      expect(outcome, isA<UpdateError>());
      expect(keptLevelOf(keptAbout('update failed').single), KeptLevel.error);
    });

    // The second is a proxy's login page: not JSON, and for the list that is
    // the network, as it is to the card's own fetch of it.
    for (final error in const [
      io.SocketException('down'),
      FormatException('<html>'),
    ]) {
      test('names the other server when the list fails with a '
          '${error.runtimeType}', () async {
        final fetchJson = parser.fetchJson;
        addTearDown(() => parser.fetchJson = fetchJson);
        parser.fetchJson = (_) async => throw error;

        final outcome = await FirmwareInstaller.install(
          source: RemoteFirmwareSource(entry: unleashed, channelId: 'release'),
          client: client,
          onState: states.add,
        );

        expect(
          (outcome as UpdateDownloadFailed).host,
          Uri.parse(parser.directoryUrl).host,
        );
      });
    }

    // Complete, and not the build: a proxy's login page, or a file damaged on
    // the way. The checksum is all that keeps it off the Flipper.
    test('does not count, or install, a file with another checksum', () async {
      final path = archiveOf({
        'update.fuf': 'manifest',
        'flipper.bin': 'image',
      });
      final outcome = await flashFromServer((response) async {
        response.add(io.File(path).readAsBytesSync());
        await response.close();
      });

      expect((outcome as UpdateError).failure.name, 'bad-download');
      expect(errorText(), l10n.firmwareErrorChecksum);
      expect(client.uploaded, isEmpty);
    });

    // The control for the whole group: the same server, with nothing wrong.
    test('is installed when it does arrive', () async {
      final build = io.File(
        archiveOf({'update.fuf': 'manifest', 'flipper.bin': 'image'}),
      ).readAsBytesSync();
      final outcome = await flashFromServer((response) async {
        response.add(build);
        await response.close();
      }, checksum: '${sha256.convert(build)}');

      expect(outcome, isA<UpdateDone>());
      expect(client.uploaded, isNotEmpty);
    });

    // An IOException as well, and nothing a VPN would help with.
    test('does not count a full disk', () {
      expect(isNetworkFailure(const io.FileSystemException('full')), isFalse);
      expect(isNetworkFailure(const io.SocketException('down')), isTrue);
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
