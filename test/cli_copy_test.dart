// The CLI's copy, paste and selection, and the key row a phone gets. #594.
//
// What users reported was that copying out of the CLI was hard and that the
// text jumped while they selected it. The vendored xterm's own changes are
// tested in `xterm_patches_test.dart`; these are the page's.

import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/remote/cli/page.dart';
import 'package:qunleashed/pages/tools/remote/cli/settings.dart';
import 'package:qunleashed/services/connection/link_service.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';

import 'fake_device.dart';
import 'picker_fakes.dart';
import 'quiet_device_title.dart';
import 'view_size.dart';

final FlipperDevice _usbDevice = flipperDevice('fake', 'Flipper');

class _FakeClient with QuietDeviceTitle implements FlipperClient {
  final text = StreamController<String>.broadcast();
  final connection = StreamController<FlipperConnectionState>.broadcast();

  /// Every write, in order, the nudge included.
  final List<Uint8List> writes = [];

  /// Everything written after the nudge, as text.
  String get typed => latin1.decode([for (final w in writes.skip(1)) ...w]);

  @override
  FlipperDevice? get connectedDevice => _usbDevice;

  @override
  Future<FlipperCliChannel> openCli(FlipperDevice device) =>
      Future<FlipperCliChannel>.value(_FakeChannel(this));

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
  Future<void> write(Uint8List bytes) {
    _client.writes.add(bytes);
    return Future<void>.value();
  }

  @override
  Future<void> close({bool backToRpc = true}) => Future<void>.value();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _wrap(Widget child) => MaterialApp(
  theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
  home: child,
);

/// Opens the page and waits until it accepts input.
Future<_FakeClient> _open(WidgetTester tester, {CliSettings? settings}) async {
  final client = _FakeClient();
  addTearDown(client.text.close);
  addTearDown(() async {
    if (!client.connection.isClosed) await client.connection.close();
  });
  await tester.pumpWidget(
    _wrap(
      CliPage(client: client, links: LinkService.instance, settings: settings),
    ),
  );
  await tester.pump();
  // Past the nudge's delay.
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump();
  return client;
}

/// Leaves the page, and runs out the timers its teardown and toasts hold.
Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(_wrap(const SizedBox.shrink()));
  await tester.pump(const Duration(seconds: 3));
}

/// The device says [output], and the page draws it.
Future<void> _say(
  WidgetTester tester,
  _FakeClient client,
  String output,
) async {
  client.text.add(output);
  await tester.pump();
  await tester.pump();
}

TerminalView _view(WidgetTester tester) =>
    tester.widget<TerminalView>(find.byType(TerminalView));

Terminal _terminalOf(WidgetTester tester) => _view(tester).terminal;

TerminalController _controllerOf(WidgetTester tester) =>
    _view(tester).controller!;

/// Everything the terminal holds, scrollback included.
String _shown(WidgetTester tester) => _terminalOf(tester).buffer.getText();

/// Selects from column [fromX] to [toX] on the buffer's line [y].
Future<void> _select(WidgetTester tester, int y, int fromX, int toX) async {
  final buffer = _terminalOf(tester).buffer;
  _controllerOf(tester)
      .setSelection(buffer.createAnchor(fromX, y), buffer.createAnchor(toX, y));
  await tester.pump();
}

/// The buffer line holding [text].
int _lineOf(WidgetTester tester, String text) {
  final lines = _terminalOf(tester).buffer.lines;
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].toString().contains(text)) return i;
  }
  throw StateError('"$text" is not on screen');
}

/// Stands in for the system clipboard: what was copied, and what a paste
/// reads.
class _Clipboard {
  _Clipboard(
    WidgetTester tester, {
    this.pasteText,
    this.readFailure,
    this.writeFailure,
  }) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      switch (call.method) {
        case 'Clipboard.setData':
          if (writeFailure case final failure?) throw failure;
          copied = (call.arguments as Map)['text'] as String?;
        case 'Clipboard.getData':
          reads++;
          if (readFailure case final failure?) throw failure;
          return <String, Object?>{'text': pasteText};
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
  }

  final String? pasteText;

  /// Thrown by a paste's read, in place of answering.
  final Object? readFailure;

  /// Thrown by a copy's write, in place of keeping the text.
  final Object? writeFailure;

  String? copied;

  /// How many times a paste read the clipboard.
  int reads = 0;
}

/// Presses [key] with [holding] held down in order, and lets them go in
/// reverse.
Future<void> _chord(
  WidgetTester tester,
  List<LogicalKeyboardKey> holding,
  LogicalKeyboardKey key,
) async {
  for (final modifier in holding) {
    await tester.sendKeyDownEvent(modifier);
  }
  await tester.sendKeyEvent(key);
  for (final modifier in holding.reversed) {
    await tester.sendKeyUpEvent(modifier);
  }
  await tester.pump();
}

Future<void> _ctrl(WidgetTester tester, LogicalKeyboardKey key) =>
    _chord(tester, [LogicalKeyboardKey.controlLeft], key);

Future<void> _cmd(WidgetTester tester, LogicalKeyboardKey key) =>
    _chord(tester, [LogicalKeyboardKey.metaLeft], key);

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Show menu'));
  await tester.pumpAndSettle();
}

Future<void> _rightClick(WidgetTester tester) async {
  await tester.tapAt(
    tester.getCenter(find.byType(TerminalView)),
    buttons: kSecondaryMouseButton,
    kind: PointerDeviceKind.mouse,
  );
  await tester.pumpAndSettle();
}

/// Whether the open menu's item [label] can be picked.
bool _menuEnabled(WidgetTester tester, String label) => tester
    .widget<PopupMenuItem<Object?>>(
      find.ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate((w) => w is PopupMenuItem),
      ),
    )
    .enabled;

/// The [IconButton] behind the tooltip [tooltip].
IconButton _button(WidgetTester tester, String tooltip) =>
    tester.widget<IconButton>(
      find.ancestor(
        of: find.byTooltip(tooltip),
        matching: find.byType(IconButton),
      ),
    );

/// Writes `line 0` to `line 299`.
Future<void> _fill(WidgetTester tester, _FakeClient client) async {
  for (var i = 0; i < 300; i++) {
    client.text.add('line $i\r\n');
  }
  await tester.pump();
  await tester.pump();
}

const _ctrlShift = [
  LogicalKeyboardKey.controlLeft,
  LogicalKeyboardKey.shiftLeft,
];

/// What a refused copy says.
const _copyRefused =
    'Could not copy (too large). Save to file keeps the whole session.';

const _disconnected = FlipperConnectionState(
  mode: FlipperMode.cli,
  device: null,
  connected: false,
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Line endings', () {
    // The Flipper's shell runs a line on CR and drops LF, so a block copied
    // anywhere but Windows ran its commands together on one line.
    testWidgets('a pasted block reaches the Flipper with CR line endings', (
      tester,
    ) async {
      final client = await _open(tester);

      _terminalOf(tester).paste('info\nps\r\nfree\n');
      await tester.pump();

      expect(client.typed, 'info\rps\rfree\r');
      await _close(tester);
    });

    // A phone keyboard commits text rather than pressing keys: a paste from
    // its own clipboard strip arrives this way, and never calls `paste`.
    testWidgets('what the phone keyboard commits goes out with CR', (
      tester,
    ) async {
      final client = await _open(tester);
      expect(tester.testTextInput.hasAnyClients, isTrue, reason: 'attached');

      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'info\nfree\n',
          selection: TextSelection.collapsed(offset: 10),
        ),
      );
      await tester.pump();

      expect(client.typed, 'info\rfree\r');
      await _close(tester);
    });

    // Some keyboards send Enter as the text `\n`, which the shell drops.
    testWidgets('an Enter the phone keyboard sends as text runs the line', (
      tester,
    ) async {
      final client = await _open(tester);

      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '\n',
          selection: TextSelection.collapsed(offset: 1),
        ),
      );
      await tester.pump();

      expect(client.typed, '\r');
      await _close(tester);
    });

    // Output can turn bracketed paste on - a file shown with `storage read`
    // - and xterm then wrapped a paste in brackets the shell types as text,
    // with its line endings untouched.
    testWidgets('a paste is never bracketed', (tester) async {
      _Clipboard(tester, pasteText: 'info\nfree');
      final client = await _open(tester);
      await _say(tester, client, '\x1b[?2004h');

      await tester.tap(find.byTooltip('Paste'));
      await tester.pump();

      expect(client.typed, 'info\rfree');
      await _close(tester);
    });

    // Only text is turned: a key goes out as it is, and Ctrl+J is the one
    // that sends LF.
    testWidgets('a key typed goes out unchanged', (tester) async {
      final client = await _open(tester);

      await _ctrl(tester, LogicalKeyboardKey.keyJ);

      expect(client.typed, '\n');
      await _close(tester);
    });
  });

  group('Output held while selecting', () {
    testWidgets('waits behind a selection, and is drawn when it goes', (
      tester,
    ) async {
      final client = await _open(tester);
      await _say(tester, client, 'first line\r\n');
      await _select(tester, _lineOf(tester, 'first line'), 0, 5);

      await _say(tester, client, 'arrived later\r\n');

      expect(_shown(tester), isNot(contains('arrived later')));
      expect(
        find.text('Paused while text is selected: 1 new line'),
        findsOneWidget,
      );

      await tester.tap(find.textContaining('Paused while text is selected'));
      await tester.pump();

      expect(_controllerOf(tester).selection, isNull);
      expect(_shown(tester), contains('arrived later'));
      expect(find.textContaining('Paused while'), findsNothing);
      await _close(tester);
    });

    testWidgets('typing lets the selection go and shows the echo', (
      tester,
    ) async {
      final client = await _open(tester);
      await _say(tester, client, 'first line\r\n');
      await _select(tester, _lineOf(tester, 'first line'), 0, 5);
      await _say(tester, client, 'echoed');

      _terminalOf(tester).textInput('x');
      await tester.pump();

      expect(_controllerOf(tester).selection, isNull);
      expect(_shown(tester), contains('echoed'));
      expect(client.typed, 'x');
      await _close(tester);
    });

    testWidgets('Clear wipes the scrollback, and what was held with it', (
      tester,
    ) async {
      final client = await _open(tester);
      await _fill(tester, client);
      await _select(tester, _lineOf(tester, 'line 299'), 0, 4);
      await _say(tester, client, 'held back\r\n');

      await tester.tap(find.byTooltip('Clear'));
      await tester.pump();

      final shown = _shown(tester);
      expect(shown, isNot(contains('line 0\n')), reason: 'the scrollback too');
      expect(shown, isNot(contains('line 299')));
      expect(shown, isNot(contains('held back')));
      expect(find.textContaining('Paused while'), findsNothing);
      await _close(tester);
    });

    testWidgets('a held partial line still shows the bar', (tester) async {
      final client = await _open(tester);
      await _say(tester, client, 'first line\r\n');
      await _select(tester, _lineOf(tester, 'first line'), 0, 5);

      await _say(tester, client, '>: ');
      expect(
        find.text('Paused while text is selected: 1 new line'),
        findsOneWidget,
      );

      await _say(tester, client, 'a\r\nb');
      expect(
        find.text('Paused while text is selected: 2 new lines'),
        findsOneWidget,
      );
      await _close(tester);
    });

    // A link that went down is news, and is not kept behind text the user
    // picked; and keys typed then let go of a selection all the same.
    testWidgets('a disconnect is said over a selection', (tester) async {
      final client = await _open(tester);
      await _say(tester, client, 'first line\r\n');
      await _select(tester, _lineOf(tester, 'first line'), 0, 5);
      await _say(tester, client, 'held\r\n');

      client.connection.add(_disconnected);
      await tester.pump();

      expect(_controllerOf(tester).selection, isNull);
      final shown = _shown(tester);
      expect(shown, contains('held'));
      expect(shown, contains('[disconnected]'));
      expect(
        shown.indexOf('held'),
        lessThan(shown.indexOf('[disconnected]')),
        reason: 'what was held first, in the order it came',
      );

      await _select(tester, _lineOf(tester, 'first line'), 0, 5);
      _terminalOf(tester).textInput('x');
      await tester.pump();
      expect(_controllerOf(tester).selection, isNull);
      await _close(tester);
    });

    // A view that loses height pops the empty rows below the cursor, and a
    // selection on one goes with them without a word to the controller.
    testWidgets('a selection lost to a shorter view lets go of what it held', (
      tester,
    ) async {
      final client = await _open(tester);
      final buffer = _terminalOf(tester).buffer;
      await _select(tester, buffer.height - 1, 0, 3);
      await _say(tester, client, 'held\r\n');
      expect(_button(tester, 'Copy').onPressed, isNotNull);

      sizeView(tester, const Size(800, 300));
      await tester.pump();
      expect(_controllerOf(tester).selection, isNull, reason: 'the setup');

      await _say(tester, client, 'next\r\n');

      final shown = _shown(tester);
      expect(shown.indexOf('held'), lessThan(shown.indexOf('next')));
      expect(find.textContaining('Paused while'), findsNothing);
      expect(_button(tester, 'Copy').onPressed, isNull);
      await _close(tester);
    });

    testWidgets('a selection lost to a shorter view is noticed with the '
        'device quiet', (tester) async {
      final client = await _open(tester);
      final buffer = _terminalOf(tester).buffer;
      await _select(tester, buffer.height - 1, 0, 3);
      await _say(tester, client, 'held\r\n');

      sizeView(tester, const Size(800, 300));
      await tester.pump();
      await tester.pump();

      expect(_shown(tester), contains('held'));
      expect(find.textContaining('Paused while'), findsNothing);
      expect(_button(tester, 'Copy').onPressed, isNull);
      await _close(tester);
    });

    // A selection left in place beside a running `log` would hold its output
    // for as long as the page stayed open.
    testWidgets('a selection that has held a megabyte is let go', (
      tester,
    ) async {
      final client = await _open(tester);
      await _say(tester, client, 'first line\r\n');
      await _select(tester, _lineOf(tester, 'first line'), 0, 5);

      await _say(tester, client, 'still held\r\n');
      expect(_controllerOf(tester).selection, isNotNull);

      // Wrapped, a megabyte is more rows than the scrollback keeps, so what
      // is checked for is the last line rather than the first.
      await _say(tester, client, '${'x' * (1 << 20)}\r\nthe last line\r\n');

      expect(_controllerOf(tester).selection, isNull);
      expect(_shown(tester), contains('the last line'));
      expect(find.textContaining('Paused while'), findsNothing);
      await _close(tester);
    });
  });

  group('Copy', () {
    testWidgets('Ctrl+C copies a selection instead of interrupting', (
      tester,
    ) async {
      final clipboard = _Clipboard(tester);
      final client = await _open(tester);
      await _say(tester, client, 'hello world\r\n');
      await _select(tester, _lineOf(tester, 'hello world'), 0, 5);

      await _ctrl(tester, LogicalKeyboardKey.keyC);

      expect(clipboard.copied, 'hello');
      expect(client.typed, isEmpty, reason: 'no ^C went to the Flipper');
      expect(_controllerOf(tester).selection, isNull);
      await _close(tester);
    });

    // The repeats of the press that copied find nothing selected, and would
    // reach the Flipper as ^C.
    testWidgets('Ctrl+C held after copying does not interrupt', (tester) async {
      final clipboard = _Clipboard(tester);
      final client = await _open(tester);
      await _say(tester, client, 'hello world\r\n');
      await _select(tester, _lineOf(tester, 'hello world'), 0, 5);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyC);
      await tester.pump();
      expect(clipboard.copied, 'hello');
      expect(client.typed, isEmpty);

      // The next press is an interrupt again, and so are its repeats.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(client.typed, '\x03\x03');
      await _close(tester);
    });

    // Ctrl+Shift+C interrupts nothing; passed on, xterm's own copy put the
    // blanks on the clipboard for the next Paste.
    testWidgets('Ctrl+Shift+C over only blank space says nothing to copy', (
      tester,
    ) async {
      final clipboard = _Clipboard(tester);
      final client = await _open(tester);
      await _say(tester, client, 'a      b\r\n');
      await _select(tester, _lineOf(tester, 'a      b'), 1, 6);

      await _chord(tester, _ctrlShift, LogicalKeyboardKey.keyC);

      expect(clipboard.copied, isNull);
      expect(client.typed, isEmpty);
      expect(_controllerOf(tester).selection, isNull);
      expect(find.textContaining('Nothing to copy'), findsOneWidget);
      await _close(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    // xterm's own copy used to take these; the view now has no shortcuts,
    // and a key let through would reach the Flipper as ^C, or as a `c`.
    testWidgets(
      'a copy key with nothing selected sends nothing',
      (tester) async {
        final client = await _open(tester);
        final apple = defaultTargetPlatform == TargetPlatform.macOS;

        await _chord(
          tester,
          apple ? [LogicalKeyboardKey.metaLeft] : _ctrlShift,
          LogicalKeyboardKey.keyC,
        );
        if (apple) {
          await _chord(tester, [
            LogicalKeyboardKey.metaLeft,
            LogicalKeyboardKey.shiftLeft,
          ], LogicalKeyboardKey.keyC);
        }

        expect(client.typed, isEmpty);
        await _close(tester);
      },
      variant: TargetPlatformVariant({
        TargetPlatform.windows,
        TargetPlatform.macOS,
      }),
    );

    // What Stop gets back is the prompt, which a selection would hold.
    testWidgets('Stop lets go of a selection', (tester) async {
      final client = await _open(tester);
      await _say(tester, client, 'hello\r\n');
      await _select(tester, _lineOf(tester, 'hello'), 0, 5);

      await tester.tap(find.byTooltip('Send Ctrl+C'));
      await tester.pump();
      await _say(tester, client, 'answer\r\n');

      expect(client.typed, '\x03');
      expect(_controllerOf(tester).selection, isNull);
      expect(_shown(tester), contains('answer'));
      await _close(tester);
    });

    // Output can turn mouse reporting on - a file shown with `storage read`
    // - and the Flipper has no mouse.
    // And xterm does not hand the view the lift of a tap that went to the
    // terminal, which is where a finger's tap asks for the keyboard.
    testWidgets('a tap with mouse reporting on types nothing, and asks for '
        'the keyboard', (tester) async {
      final client = await _open(tester);
      await _say(tester, client, '\x1b[?1000h');
      tester.testTextInput.log.clear();

      await tester.tap(find.byType(TerminalView));
      await tester.pump(kDoubleTapTimeout);

      expect(client.typed, isEmpty);
      expect(
        tester.testTextInput.log.map((call) => call.method),
        contains('TextInput.show'),
      );
      await _close(tester);
    });

    testWidgets('Ctrl+C with nothing selected still interrupts', (
      tester,
    ) async {
      final clipboard = _Clipboard(tester);
      final client = await _open(tester);

      await _ctrl(tester, LogicalKeyboardKey.keyC);

      expect(client.typed, '\x03');
      expect(clipboard.copied, isNull);
      await _close(tester);
    });

    testWidgets('Ctrl+A selects the scrollback, not only the screen', (
      tester,
    ) async {
      final clipboard = _Clipboard(tester);
      final client = await _open(tester);
      await _fill(tester, client);

      await _ctrl(tester, LogicalKeyboardKey.keyA);
      await tester.tap(find.byTooltip('Copy'));
      await tester.pump();

      expect(clipboard.copied, startsWith('line 0\n'));
      expect(clipboard.copied, contains('line 299'));
      expect(clipboard.copied, isNot(endsWith('\n')));
      await _close(tester);
    });

    // It ends on the cursor's line, not the last row: a shorter view pops the
    // empty rows below the cursor, and a selection ending on one goes too.
    testWidgets('Ctrl+A survives the view getting shorter', (tester) async {
      final client = await _open(tester);
      await _say(tester, client, 'hello\r\n');

      await _ctrl(tester, LogicalKeyboardKey.keyA);
      sizeView(tester, const Size(800, 300));
      await tester.pump();

      expect(_controllerOf(tester).selection, isNotNull);
      await _close(tester);
    });

    // Windows reports AltGr as Ctrl+Alt, and AltGr+A is ą on a Polish layout.
    testWidgets('Ctrl+Alt+A types rather than selecting all', (tester) async {
      final client = await _open(tester);
      await _say(tester, client, 'hello\r\n');

      await _chord(tester, [
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.altLeft,
      ], LogicalKeyboardKey.keyA);

      expect(_controllerOf(tester).selection, isNull);
      await _close(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('Copy all copies the scrollback without selecting it', (
      tester,
    ) async {
      final clipboard = _Clipboard(tester);
      final client = await _open(tester);
      await _fill(tester, client);

      await _openMenu(tester);
      await tester.tap(find.text('Copy all'));
      await tester.pumpAndSettle();

      expect(clipboard.copied, startsWith('line 0\n'));
      expect(clipboard.copied, endsWith('line 299'));
      expect(find.text('Copied'), findsOneWidget);
      expect(_controllerOf(tester).selection, isNull);
      await _close(tester);
    });

    // Android carries a clipboard write in one transaction capped near a
    // megabyte, which a long session is over; Save to file is not.
    testWidgets('a refused Copy all points at Save to file', (tester) async {
      _Clipboard(
        tester,
        writeFailure: PlatformException(code: 'error', message: 'too large'),
      );
      final client = await _open(tester);
      await _fill(tester, client);

      await _openMenu(tester);
      await tester.tap(find.text('Copy all'));
      await tester.pump();
      await tester.pump();

      expect(find.text(_copyRefused), findsOneWidget);
      await _close(tester);
    });

    // Select all and Copy is the same scrollback by another road.
    testWidgets('a refused copy of a selection points there too', (
      tester,
    ) async {
      _Clipboard(
        tester,
        writeFailure: PlatformException(code: 'error', message: 'too large'),
      );
      final client = await _open(tester);
      await _fill(tester, client);

      await _ctrl(tester, LogicalKeyboardKey.keyA);
      await tester.tap(find.byTooltip('Copy'));
      await tester.pump();
      await tester.pump();

      expect(find.text(_copyRefused), findsOneWidget);
      await _close(tester);
    });

    // The clipboard keeps what it held, and the next Paste would type it.
    // Spaces between words, because a blank row reads as nothing at all and
    // never reaches the trim.
    testWidgets('copying only blank space says so', (tester) async {
      final clipboard = _Clipboard(tester);
      final client = await _open(tester);
      await _say(tester, client, 'a      b\r\n');
      await _select(tester, _lineOf(tester, 'a      b'), 1, 6);

      await tester.tap(find.byTooltip('Copy'));
      await tester.pump();

      expect(clipboard.copied, isNull);
      expect(
        find.text('Nothing to copy: only blank space is selected'),
        findsOneWidget,
      );
      await _close(tester);
    });

    // A click that moved a few pixels over blank space selects some, and
    // the key should still stop a running `log`.
    testWidgets('Ctrl+C over only blank space interrupts', (tester) async {
      final clipboard = _Clipboard(tester);
      final client = await _open(tester);
      await _say(tester, client, 'a      b\r\n');
      await _select(tester, _lineOf(tester, 'a      b'), 1, 6);

      await _ctrl(tester, LogicalKeyboardKey.keyC);

      expect(client.typed, '\x03');
      expect(clipboard.copied, isNull);
      expect(_controllerOf(tester).selection, isNull);
      expect(find.textContaining('Nothing to copy'), findsNothing);
      await _close(tester);
    });

    // xterm's own default range for the whole buffer ends a cell short.
    testWidgets('Copy all keeps the last cell of a full last row', (
      tester,
    ) async {
      final clipboard = _Clipboard(tester);
      final client = await _open(tester);
      await _fill(tester, client);
      final width = _terminalOf(tester).viewWidth;
      final row = String.fromCharCodes([
        for (var i = 0; i < width; i++) 0x61 + i % 26,
      ]);
      await _say(tester, client, row);

      await _openMenu(tester);
      await tester.tap(find.text('Copy all'));
      await tester.pump();

      expect(clipboard.copied, endsWith('\n$row'));
      await _close(tester);
    });

    testWidgets('Copy all and Save wait for something to copy', (tester) async {
      final client = await _open(tester);
      await _say(tester, client, 'hello\r\n');
      await tester.tap(find.byTooltip('Clear'));
      await tester.pump();
      // Nor is blank space.
      await _say(tester, client, '   \r\n');

      await _openMenu(tester);

      expect(_menuEnabled(tester, 'Copy all'), isFalse);
      expect(_menuEnabled(tester, 'Save to file'), isFalse);
      expect(_menuEnabled(tester, 'Select all'), isTrue);
      await _close(tester);
    });

    testWidgets('Save to file hands the picker the whole session', (
      tester,
    ) async {
      final picker = StubFilePicker(
        saved: Uri.file('/logs/flipper-cli.txt', windows: false),
      );
      FilePickerPlatform.instance = picker;
      final client = await _open(tester);
      await _fill(tester, client);
      await _say(tester, client, '>: ');

      await _openMenu(tester);
      await tester.tap(find.text('Save to file'));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));

      final saved = utf8.decode(picker.savedBytes!);
      expect(saved, startsWith('line 0\n'));
      expect(saved, endsWith('line 299\n>:\n'));
      expect(find.text('Session saved'), findsOneWidget);
      await _close(tester);
    });

    testWidgets('a save that fails says why, and can be tried again', (
      tester,
    ) async {
      FilePickerPlatform.instance = StubFilePicker(
        failure: PlatformException(code: 'denied', message: 'folder denied'),
      );
      final client = await _open(tester);
      await _say(tester, client, 'worth keeping\r\n');

      await _openMenu(tester);
      await tester.tap(find.text('Save to file'));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));

      expect(
        find.text('Could not save the session: folder denied'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 3));
      await _openMenu(tester);
      expect(_menuEnabled(tester, 'Save to file'), isTrue);
      await _close(tester);
    });

    testWidgets('a cancelled save says nothing', (tester) async {
      FilePickerPlatform.instance = StubFilePicker();
      final client = await _open(tester);
      await _say(tester, client, 'worth keeping\r\n');

      await _openMenu(tester);
      await tester.tap(find.text('Save to file'));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));

      expect(find.text('Session saved'), findsNothing);
      expect(find.textContaining('Could not save'), findsNothing);
      await _close(tester);
    });
  });

  group('Key row', () {
    testWidgets('sends the arrows and Tab a phone keyboard lacks', (
      tester,
    ) async {
      final client = await _open(tester);

      await tester.tap(find.byTooltip('Up'));
      await tester.tap(find.byTooltip('Down'));
      await tester.tap(find.byTooltip('Left'));
      await tester.tap(find.byTooltip('Right'));
      await tester.tap(find.text('Tab'));
      await tester.tap(find.text('Esc'));
      await tester.pump();

      expect(client.typed, '\x1b[A\x1b[B\x1b[D\x1b[C\t\x1b');
      await _close(tester);
    });

    testWidgets('Copy is there only while something is selected', (
      tester,
    ) async {
      final clipboard = _Clipboard(tester);
      final client = await _open(tester);
      await _say(tester, client, 'A1B2C3D4\r\n');

      IconButton copy() => _button(tester, 'Copy');
      expect(copy().onPressed, isNull);

      await _select(tester, _lineOf(tester, 'A1B2C3D4'), 0, 8);
      expect(copy().onPressed, isNotNull);

      await tester.tap(find.byTooltip('Copy'));
      await tester.pump();
      expect(clipboard.copied, 'A1B2C3D4');
      await _close(tester);
    });

    testWidgets('Paste types the clipboard with CR line endings', (
      tester,
    ) async {
      _Clipboard(tester, pasteText: 'storage list /ext\nfree');
      final client = await _open(tester);

      await tester.tap(find.byTooltip('Paste'));
      await tester.pump();

      expect(client.typed, 'storage list /ext\rfree');
      await _close(tester);
    });

    testWidgets('a clipboard that cannot be read says so', (tester) async {
      _Clipboard(
        tester,
        readFailure: PlatformException(code: 'denied', message: 'no access'),
      );
      final client = await _open(tester);

      await tester.tap(find.byTooltip('Paste'));
      await tester.pump();
      await tester.pump();

      expect(find.text('Could not paste: no access'), findsOneWidget);
      expect(client.typed, isEmpty);
      await _close(tester);
    });

    testWidgets('is not shown on a desktop', (tester) async {
      await _open(tester);

      expect(find.text('Tab'), findsNothing);
      await _close(tester);
    }, variant: TargetPlatformVariant.desktop());
  });

  group('Desktop', () {
    testWidgets('a right-click offers copy, paste and select all', (
      tester,
    ) async {
      final clipboard = _Clipboard(tester);
      final client = await _open(tester);
      await _say(tester, client, 'hello world\r\n');
      await _select(tester, _lineOf(tester, 'hello world'), 6, 11);

      await _rightClick(tester);

      expect(find.text('Paste'), findsOneWidget);
      expect(find.text('Select all'), findsOneWidget);
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();

      expect(clipboard.copied, 'world');
      await _close(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('each item of the right-click menu does its own thing', (
      tester,
    ) async {
      final clipboard = _Clipboard(tester, pasteText: 'info\nfree');
      final client = await _open(tester);
      await _fill(tester, client);

      await _rightClick(tester);
      expect(_menuEnabled(tester, 'Copy'), isFalse, reason: 'none selected');
      await tester.tap(find.text('Select all'));
      await tester.pumpAndSettle();
      await _rightClick(tester);
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();
      expect(clipboard.copied, startsWith('line 0\n'));

      await _rightClick(tester);
      await tester.tap(find.text('Paste'));
      await tester.pumpAndSettle();
      expect(client.typed, 'info\rfree');

      await _rightClick(tester);
      await tester.tap(find.text('Clear'));
      await tester.pumpAndSettle();
      expect(_shown(tester), isNot(contains('line 299')));
      await _close(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    // Ctrl+V was xterm's own paste, which let a failed read go unheard; and
    // Ctrl+Shift+V is where a Linux hand reaches.
    testWidgets('Ctrl+V and Ctrl+Shift+V paste with CR line endings', (
      tester,
    ) async {
      _Clipboard(tester, pasteText: 'info\nfree');
      final client = await _open(tester);

      await _ctrl(tester, LogicalKeyboardKey.keyV);
      await tester.pump();
      await _chord(tester, _ctrlShift, LogicalKeyboardKey.keyV);
      await tester.pump();

      expect(client.typed, 'info\rfreeinfo\rfree');
      await _close(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    // As Paste in the menus is off then.
    testWidgets('a keyboard paste with the session down reads nothing', (
      tester,
    ) async {
      final clipboard = _Clipboard(tester, pasteText: 'info');
      final client = await _open(tester);
      client.connection.add(_disconnected);
      await tester.pump();

      await _ctrl(tester, LogicalKeyboardKey.keyV);
      await tester.pump();

      expect(clipboard.reads, 0);
      expect(client.typed, isEmpty);
      await _close(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('a keyboard paste that cannot read the clipboard says so', (
      tester,
    ) async {
      _Clipboard(
        tester,
        readFailure: PlatformException(code: 'denied', message: 'no access'),
      );
      final client = await _open(tester);

      await _ctrl(tester, LogicalKeyboardKey.keyV);
      await tester.pump();

      expect(find.text('Could not paste: no access'), findsOneWidget);
      expect(client.typed, isEmpty);
      await _close(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });

  // On Apple, Cmd copies and selects, and Ctrl+C is always the interrupt.
  group('Apple', () {
    testWidgets('Cmd+C copies a selection and lets go of it', (tester) async {
      final clipboard = _Clipboard(tester);
      final client = await _open(tester);
      await _say(tester, client, 'hello world\r\n');
      await _select(tester, _lineOf(tester, 'hello world'), 0, 5);
      await _say(tester, client, 'held\r\n');

      await _cmd(tester, LogicalKeyboardKey.keyC);

      expect(clipboard.copied, 'hello');
      expect(client.typed, isEmpty);
      expect(_controllerOf(tester).selection, isNull);
      expect(_shown(tester), contains('held'));
      await _close(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('Cmd+C over only blank space says nothing to copy', (
      tester,
    ) async {
      final clipboard = _Clipboard(tester);
      final client = await _open(tester);
      final buffer = _terminalOf(tester).buffer;
      await _select(tester, buffer.height - 1, 0, 10);

      await _cmd(tester, LogicalKeyboardKey.keyC);

      expect(clipboard.copied, isNull);
      expect(client.typed, isEmpty);
      expect(_controllerOf(tester).selection, isNull);
      expect(find.textContaining('Nothing to copy'), findsOneWidget);
      await _close(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('Ctrl+C interrupts even with a selection', (tester) async {
      final clipboard = _Clipboard(tester);
      final client = await _open(tester);
      await _say(tester, client, 'hello world\r\n');
      await _select(tester, _lineOf(tester, 'hello world'), 0, 5);

      await _ctrl(tester, LogicalKeyboardKey.keyC);

      expect(client.typed, '\x03');
      expect(clipboard.copied, isNull);
      await _close(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('Cmd+A selects the scrollback', (tester) async {
      final clipboard = _Clipboard(tester);
      final client = await _open(tester);
      await _fill(tester, client);

      await _cmd(tester, LogicalKeyboardKey.keyA);
      await _cmd(tester, LogicalKeyboardKey.keyC);

      expect(clipboard.copied, startsWith('line 0\n'));
      await _close(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  });

  group('Text size', () {
    testWidgets('steps from the menu, and is remembered', (tester) async {
      final settings = CliSettings();
      addTearDown(settings.dispose);
      await _open(tester, settings: settings);
      expect(_view(tester).textStyle.fontSize, 10, reason: 'a phone\'s size');

      await _openMenu(tester);
      await tester.tap(find.byTooltip('Larger text'));
      await tester.pumpAndSettle();

      expect(_view(tester).textStyle.fontSize, 11);
      expect(find.text('11'), findsOneWidget, reason: 'the menu stays open');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getDouble('cli.font_size'), 11);
      await _close(tester);
    });

    testWidgets('a stored size is the one the page opens with', (tester) async {
      SharedPreferences.setMockInitialValues({'cli.font_size': 15.0});
      final settings = CliSettings();
      addTearDown(settings.dispose);
      await _open(tester, settings: settings);

      expect(_view(tester).textStyle.fontSize, 15);
      await _close(tester);
    });

    testWidgets('a stored size past the largest opens at the largest', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'cli.font_size': 100.0});
      final settings = CliSettings();
      addTearDown(settings.dispose);
      await _open(tester, settings: settings);
      expect(_view(tester).textStyle.fontSize, CliSettings.maxFontSize);

      await _openMenu(tester);
      expect(_button(tester, 'Larger text').onPressed, isNull);
      expect(_button(tester, 'Smaller text').onPressed, isNotNull);
      await _close(tester);
    });

    testWidgets('a stored value that is not a size is the default', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'cli.font_size': 'big'});
      final settings = CliSettings();
      addTearDown(settings.dispose);
      await _open(tester, settings: settings);

      expect(_view(tester).textStyle.fontSize, 10);
      await _close(tester);
    });

    testWidgets('Smaller steps down, and is remembered', (tester) async {
      final settings = CliSettings();
      addTearDown(settings.dispose);
      await _open(tester, settings: settings);

      await _openMenu(tester);
      await tester.tap(find.byTooltip('Smaller text'));
      await tester.pumpAndSettle();

      expect(_view(tester).textStyle.fontSize, 9);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getDouble('cli.font_size'), 9);
      await _close(tester);
    });

    testWidgets('a desktop opens at 13', (tester) async {
      final settings = CliSettings();
      addTearDown(settings.dispose);
      await _open(tester, settings: settings);

      expect(_view(tester).textStyle.fontSize, 13);
      await _close(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });
}
