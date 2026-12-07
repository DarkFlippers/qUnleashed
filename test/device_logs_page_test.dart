import 'dart:async';
import 'dart:convert';
import 'dart:io' show FileSystemException, OSError;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/remote/logs/page.dart';
import 'package:qunleashed/services/connection/link_service.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_device.dart';
import 'picker_fakes.dart';
import 'quiet_device_title.dart';

final FlipperDevice _usbDevice = flipperDevice('fake', 'Flipper');

/// One info line as the firmware writes it.
String _logLine(String message) =>
    '1234 \x1b[0;32m[I][Tag] \x1b[0m$message\r\n';

/// A CLI that answers Ctrl+C with a prompt, as the firmware does, and records
/// everything sent to it and the close, in one ordered list.
class _FakeClient with QuietDeviceTitle implements FlipperClient {
  final text = StreamController<String>.broadcast();
  final connection = StreamController<FlipperConnectionState>.broadcast();

  /// What the page sent, decoded, with `close` where the channel was closed.
  final List<String> sent = [];

  /// Whether Ctrl+C brings a prompt back. Off, a start has to wait it out.
  bool answersCtrlC = true;

  /// Set, every write is recorded and then rejected with it.
  Object? writeFailure;

  @override
  FlipperDevice? get connectedDevice => _usbDevice;

  @override
  Future<FlipperCliChannel> openCli(FlipperDevice device) =>
      Future<FlipperCliChannel>.value(_FakeChannel(this));

  Future<void> _write(Uint8List bytes) {
    final decoded = latin1.decode(bytes);
    sent.add(decoded);
    final failure = writeFailure;
    if (failure != null) return Future<void>.error(failure);
    if (decoded == '\x03' && answersCtrlC) {
      scheduleMicrotask(() => text.add('^C\r\n>: '));
    }
    return Future<void>.value();
  }

  /// The firmware's answer to `log <level>`, then one log line.
  void answerLog(String level, String message) {
    text.add('log $level\r\nCurrent log level: $level\r\n');
    text.add('Use <log ?> to list available log levels\r\n');
    text.add('Press CTRL+C to stop...\r\n');
    text.add(_logLine(message));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeChannel implements FlipperCliChannel {
  _FakeChannel(this._client);

  final _FakeClient _client;

  @override
  FlipperDevice get device => _usbDevice;

  @override
  bool get isOpen => true;

  @override
  Stream<String> get text => _client.text.stream;

  @override
  Stream<FlipperConnectionState> get connection => _client.connection.stream;

  @override
  Future<void> write(Uint8List bytes) => _client._write(bytes);

  @override
  Future<void> close({bool backToRpc = true}) {
    _client.sent.add('close');
    return Future<void>.value();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _wrap(Widget child) => MaterialApp(
  theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
  home: child,
);

/// Opens the page and lets it get as far as typing its first `log` command.
Future<_FakeClient> _open(
  WidgetTester tester, {
  bool answersCtrlC = true,
}) async {
  final client = _FakeClient()..answersCtrlC = answersCtrlC;
  addTearDown(client.text.close);
  // A controller a test closed hands back the future it made under the fake
  // clock, and awaiting that after the body never completes.
  addTearDown(() async {
    if (!client.connection.isClosed) await client.connection.close();
  });
  await tester.pumpWidget(
    _wrap(DeviceLogsPage(client: client, links: LinkService.instance)),
  );
  await tester.pump();
  // Past the nudge's delay; the prompt comes back in a microtask.
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump();
  return client;
}

/// Stream events land in a microtask after the frame that flushed them, so
/// what they change is drawn one frame later.
Future<void> _deliver(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(_wrap(const SizedBox.shrink()));
  await tester.pump(const Duration(seconds: 3));
}

bool _enabled(WidgetTester tester, String tooltip) =>
    tester
        .widget<IconButton>(
          find.ancestor(
            of: find.byTooltip(tooltip),
            matching: find.byType(IconButton),
          ),
        )
        .onPressed !=
    null;

void main() {
  testWidgets('opening the page starts the log at info', (tester) async {
    final client = await _open(tester);

    expect(client.sent, ['\x01', '\x03', 'log info\r']);
    await _close(tester);
  });

  testWidgets('shows the log and none of the CLI around it', (tester) async {
    final client = await _open(tester);
    client.answerLog('info', 'Key A found');
    await _deliver(tester);

    expect(find.text('1234 [I][Tag] Key A found'), findsOneWidget);
    expect(find.textContaining('Press CTRL+C'), findsNothing);
    expect(find.textContaining('Current log level'), findsNothing);
    await _close(tester);
  });

  testWidgets('lines keep appearing once the log is showing', (tester) async {
    final client = await _open(tester);
    client.answerLog('info', 'first');
    await _deliver(tester);
    client.answerLog('info', 'second');
    await _deliver(tester);

    expect(find.text('1234 [I][Tag] second'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('a level change stops the log and types it again', (
    tester,
  ) async {
    final client = await _open(tester);
    client.sent.clear();

    await tester.tap(find.text('Warning'));
    await _deliver(tester);

    expect(client.sent, ['\x03', 'log warn\r']);
    await _close(tester);
  });

  testWidgets('the command waits for the prompt, then types regardless', (
    tester,
  ) async {
    final client = await _open(tester, answersCtrlC: false);
    expect(client.sent, ['\x01', '\x03']);

    await tester.pump(const Duration(milliseconds: 1600));
    expect(client.sent, ['\x01', '\x03', 'log info\r']);
    await _close(tester);
  });

  testWidgets('Stop interrupts the log and hides what is still in flight', (
    tester,
  ) async {
    final client = await _open(tester);
    client.answerLog('info', 'before');
    await _deliver(tester);
    client.sent.clear();
    // The line in flight lands before the prompt, as it would on a device.
    client.answersCtrlC = false;

    await tester.tap(find.byTooltip('Stop'));
    await tester.pump();
    client.text.add(_logLine('after'));
    await _deliver(tester);

    expect(client.sent, ['\x03']);
    expect(find.text('1234 [I][Tag] before'), findsOneWidget);
    expect(find.textContaining('after'), findsNothing);
    expect(find.byTooltip('Start'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('Start after Stop types the command again', (tester) async {
    final client = await _open(tester);
    await tester.tap(find.byTooltip('Stop'));
    await tester.pump();
    client.sent.clear();

    await tester.tap(find.byTooltip('Start'));
    await _deliver(tester);

    expect(client.sent, ['\x03', 'log info\r']);
    await _close(tester);
  });

  testWidgets('Clear and Save need something to act on', (tester) async {
    final client = await _open(tester);
    expect(_enabled(tester, 'Clear'), isFalse);
    expect(_enabled(tester, 'Save'), isFalse);

    client.answerLog('info', 'something');
    await _deliver(tester);
    expect(_enabled(tester, 'Clear'), isTrue);
    expect(_enabled(tester, 'Save'), isTrue);

    await tester.tap(find.byTooltip('Clear'));
    await tester.pump();
    expect(find.text('1234 [I][Tag] something'), findsNothing);
    expect(_enabled(tester, 'Save'), isFalse);
    await _close(tester);
  });

  testWidgets('leaving interrupts the log before handing the link back', (
    tester,
  ) async {
    final client = await _open(tester);
    client.sent.clear();

    await _close(tester);

    expect(client.sent, ['\x03', 'close']);
  });

  group('while a start waits for the prompt', () {
    // The generation check is all that keeps these from typing a command the
    // user no longer wants. Typed after dispose's interrupt, `log` would eat
    // what close() types to switch back to RPC.
    testWidgets('leaving types nothing after the interrupt', (tester) async {
      final client = await _open(tester, answersCtrlC: false);

      await _close(tester);

      expect(client.sent, ['\x01', '\x03', '\x03', 'close']);
    });

    testWidgets('a level change types only the newer level', (tester) async {
      final client = await _open(tester, answersCtrlC: false);

      await tester.tap(find.text('Warning'));
      await tester.pump(const Duration(seconds: 2));

      expect(client.sent, ['\x01', '\x03', '\x03', 'log warn\r']);
      await _close(tester);
    });

    testWidgets('Stop types no command', (tester) async {
      final client = await _open(tester, answersCtrlC: false);

      await tester.tap(find.byTooltip('Stop'));
      await tester.pump(const Duration(seconds: 2));

      expect(client.sent, ['\x01', '\x03', '\x03']);
      await _close(tester);
    });
  });

  group('when the link drops', () {
    const down = FlipperConnectionState(
      mode: FlipperMode.cli,
      device: null,
      connected: false,
    );
    const up = FlipperConnectionState(
      mode: FlipperMode.cli,
      device: null,
      connected: true,
    );

    testWidgets('the log starts again when it comes back', (tester) async {
      final client = await _open(tester);
      client.sent.clear();

      client.connection.add(down);
      await _deliver(tester);
      expect(find.text('[disconnected]'), findsOneWidget);

      client.connection.add(up);
      await _deliver(tester);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();

      expect(client.sent, ['\x01', '\x03', 'log info\r']);
      await _close(tester);
    });

    testWidgets('a log stopped before it stays stopped', (tester) async {
      final client = await _open(tester);
      await tester.tap(find.byTooltip('Stop'));
      await tester.pump();
      client.sent.clear();

      client.connection.add(down);
      await _deliver(tester);
      client.connection.add(up);
      await _deliver(tester);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();

      expect(client.sent, ['\x01']);
      await _close(tester);
    });

    testWidgets('a channel that ends without a last state says so', (
      tester,
    ) async {
      final client = await _open(tester);
      unawaited(client.connection.close());
      await _deliver(tester);

      expect(find.text('[disconnected]'), findsOneWidget);
      await tester.tap(find.byTooltip('Stop'));
      await tester.pump();
      expect(
        _enabled(tester, 'Start'),
        isFalse,
        reason: 'Start would write to a channel that is gone',
      );
      await _close(tester);
    });
  });

  testWidgets('a command nothing answers is reported and can be retried', (
    tester,
  ) async {
    final client = await _open(tester);
    expect(find.textContaining('did not start'), findsNothing);

    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    expect(find.textContaining('did not start its log'), findsOneWidget);
    expect(find.text('The log is stopped'), findsNothing, reason: 'a notice');
    expect(_enabled(tester, 'Start'), isTrue);

    client.sent.clear();
    await tester.tap(find.byTooltip('Start'));
    await _deliver(tester);
    expect(client.sent, ['\x03', 'log info\r']);
    await _close(tester);
  });

  testWidgets('a log line before the deadline counts as started', (
    tester,
  ) async {
    final client = await _open(tester);
    client.text.add(_logLine('early'));
    await _deliver(tester);

    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    expect(find.textContaining('did not start'), findsNothing);
    expect(find.byTooltip('Stop'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('each write the link refuses is shown', (tester) async {
    final client = await _open(tester);
    client.answerLog('info', 'running');
    await _deliver(tester);
    client.writeFailure = StateError('link gone');

    await tester.tap(find.text('Warning'));
    await _deliver(tester);
    await tester.tap(find.byTooltip('Stop'));
    await _deliver(tester);

    expect(find.textContaining('[not sent: '), findsNWidgets(2));
    client.writeFailure = null;
    await _close(tester);
  });

  group('Save', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    Future<_FakeClient> openWithLog(WidgetTester tester) async {
      final client = await _open(tester);
      client.answerLog('info', 'worth keeping');
      await _deliver(tester);
      return client;
    }

    testWidgets('hands the picker the log and says it is saved', (
      tester,
    ) async {
      final picker = StubFilePicker(
        saved: Uri.file('/logs/flipper-log.txt', windows: false),
      );
      FilePickerPlatform.instance = picker;
      await openWithLog(tester);

      await tester.tap(find.byTooltip('Save'));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));

      expect(utf8.decode(picker.savedBytes!), '1234 [I][Tag] worth keeping\n');
      expect(find.text('Log saved'), findsOneWidget);
      await _close(tester);
    });

    testWidgets('names why a save failed, and can be tried again', (
      tester,
    ) async {
      FilePickerPlatform.instance = StubFilePicker(
        failure: const FileSystemException(
          'Cannot open file',
          '/logs/flipper-log.txt',
          OSError('No space left on device', 28),
        ),
      );
      await openWithLog(tester);

      await tester.tap(find.byTooltip('Save'));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));

      expect(
        find.text('Could not save the log: No space left on device'),
        findsOneWidget,
      );
      expect(_enabled(tester, 'Save'), isTrue);
      await _close(tester);
    });

    testWidgets('a cancelled save says nothing', (tester) async {
      FilePickerPlatform.instance = StubFilePicker();
      await openWithLog(tester);

      await tester.tap(find.byTooltip('Save'));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));

      expect(find.textContaining('saved'), findsNothing);
      expect(find.textContaining('Could not save'), findsNothing);
      await _close(tester);
    });
  });
}
