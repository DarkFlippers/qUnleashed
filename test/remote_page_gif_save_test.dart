// The gif save on the Remote page, both halves of it: the file lands in the
// recordings folder and the save copies it to the clipboard - and when that
// copy does not happen, the kept line says so while the save still reports
// good.
//
// Neither half had a test. The save predates the branch (14194cd4 added the
// recorder, copy-on-save with it), and the routing through
// `copyFileToClipboard` (b14e652) turned the page's catch dead - a failed
// write is `false`, never an exception - so between those two a failed copy
// left no trace at all. Reading the boolean back is what this change
// restored, and the two scenes are the two outcomes of that read: the copy
// that lands, and the one that does not.

import 'dart:async';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/remote/desktop/page.dart';
import 'package:qunleashed/services/logging.dart' show KeptLevel;
import 'package:qunleashed/services/storage/documents_root.dart'
    show kAppDocumentsFolderName;
import 'package:qunleashed/services/storage/paths.dart'
    show debugUseDocumentsRoot, kRecordingsFolderName;
import 'package:qunleashed/theme/theme.dart';

import 'documents_root_fakes.dart';
import 'fake_system_clipboard.dart';
import 'kept_lines.dart';
import 'pump_until.dart';
import 'quiet_device_title.dart';
import 'view_size.dart';

/// Enough of a client for the page to open a session over and for the test to
/// feed it one frame. Shaped like the fakes in `remote_page_wrist_input_test`
/// rather than shared with them: that one pins wrist input, this one the save
/// that follows it.
class _FakeBinding implements FlipperSessionBinding {
  _FakeBinding(this._client);

  final _FakeClient _client;

  @override
  FlipperDevice? get device => null;

  @override
  bool get isAlive => _client.isConnected;

  /// The remote session reads [isAlive] alone; nothing here reconnects.
  @override
  bool get isConnecting => false;

  @override
  T run<T>(T Function() body) => body();
}

class _FakeClient with QuietDeviceTitle implements FlipperClient {
  final broadcast = StreamController<Main>.broadcast();
  final connection = StreamController<FlipperConnectionState>.broadcast();

  bool connected = true;

  @override
  bool get isConnected => connected;

  @override
  FlipperSessionBinding bindCurrentSession() => _FakeBinding(this);

  @override
  Stream<Main> get broadcastStream => broadcast.stream;

  @override
  Stream<Main> get notificationStream => broadcast.stream;

  @override
  Stream<FlipperConnectionState> get connectionStream => connection.stream;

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
    onSent?.call();
    return const <Main>[];
  }

  @override
  Future<void> sendRpc(
    Main message, {
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    Duration sendTimeout = const Duration(seconds: 30),
  }) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _wrap(Widget child) => MaterialApp(
  theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
  home: child,
);

void main() {
  installFakeSystemClipboard();

  /// The page, in the narrow layout the action pills render in.
  Future<_FakeClient> openPage(WidgetTester tester) async {
    final client = _FakeClient();
    sizeView(tester, const Size(390, 844));
    await tester.pumpWidget(_wrap(RemoteControlPage(client: client)));
    // The session's own start-up is real async even when the link is a fake;
    // settle the real event loop before any of this means anything, as the
    // wrist test's harness does.
    await tester.runAsync(pumpEventQueue);
    await tester.pumpAndSettle();
    return client;
  }

  /// Records one frame and taps Save in the export dialog, leaving the encode
  /// - a real isolate - and everything after it to the caller's [runUntil].
  Future<void> recordAndTapSave(WidgetTester tester, _FakeClient client) async {
    await tester.tap(find.byIcon(Icons.gif_box_outlined));
    await tester.pump();

    // One frame: the 1bpp buffer the Flipper sends, all-background. The
    // recorder takes it while its state is recording, which the tap above
    // armed through the session's flag.
    client.broadcast.add(
      Main()..guiScreenFrame = ScreenFrame(data: Uint8List(1024)),
    );
    await tester.pump();

    await tester.tap(find.byIcon(Icons.stop_rounded));
    await tester.pumpAndSettle();

    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Save'),
      ),
    );
    await tester.pump();
  }

  testWidgets('a saved gif lands on disk and on the clipboard', (tester) async {
    recordKeptLines();
    final clipboard = FakeSystemClipboard();
    final root = useTempRoot();
    debugUseDocumentsRoot(root);
    addTearDown(() => debugUseDocumentsRoot(null));

    final client = await openPage(tester);
    await recordAndTapSave(tester, client);

    // The encode runs in a real isolate, the file write and the clipboard
    // write are real I/O: the fake clock runs none of it, so the wait is
    // slices of the real clock interleaved with pumps - the pattern in
    // `pump_until.dart`. The toast is part of the waited-for condition
    // because it lands in the fake zone after the copy, on a pump of its own.
    await runUntil(
      tester,
      () => find
          .textContaining('GIF copied to clipboard and saved')
          .evaluate()
          .isNotEmpty,
      reason: 'the save landed and the toast names the clipboard first',
    );

    final dir = io.Directory(
      '${root.path}${io.Platform.pathSeparator}$kAppDocumentsFolderName'
      '${io.Platform.pathSeparator}$kRecordingsFolderName',
    );
    final files = dir.listSync().whereType<io.File>().toList();
    expect(files, hasLength(1), reason: 'exactly the one recording');
    expect(files.single.path, endsWith('.gif'));
    expect(
      clipboard.copied,
      isNotNull,
      reason: 'the same save copied the file to the clipboard',
    );
    expect(
      clipboard.copiedName,
      matches(RegExp(r'^flipper_recording_\d+\.gif$')),
      reason: 'the paste target is told what to name the file it fetches',
    );
    expect(
      keptAbout('[Remote] recording saved but not copied'),
      isEmpty,
      reason: 'a copy that landed keeps nothing',
    );
  });

  testWidgets(
    'a copy that did not land is kept, and the save still reports good',
    (tester) async {
      recordKeptLines();
      // The refusal super_clipboard surfaces: a write the platform refused,
      // thrown where the platform would throw it.
      final clipboard = FakeSystemClipboard(
        writeFailure: PlatformException(code: 'refused'),
      );
      final root = useTempRoot();
      debugUseDocumentsRoot(root);
      addTearDown(() => debugUseDocumentsRoot(null));

      final client = await openPage(tester);
      await recordAndTapSave(tester, client);

      await runUntil(
        tester,
        () => find.textContaining('GIF saved').evaluate().isNotEmpty,
        reason: 'the save reports good even though the copy did not land',
      );

      final dir = io.Directory(
        '${root.path}${io.Platform.pathSeparator}$kAppDocumentsFolderName'
        '${io.Platform.pathSeparator}$kRecordingsFolderName',
      );
      final files = dir.listSync().whereType<io.File>().toList();
      expect(files, hasLength(1), reason: 'the file still landed');
      expect(clipboard.copied, isNull, reason: 'the write was refused');
      final kept = keptAbout('[Remote] recording saved but not copied');
      expect(
        kept,
        hasLength(1),
        reason: 'the failed copy is the one record that it happened',
      );
      expect(keptLevelOf(kept.single), KeptLevel.caught);
    },
  );
}
