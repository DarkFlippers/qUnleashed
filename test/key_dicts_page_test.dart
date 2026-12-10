// The Key Dictionaries tool end to end over an in-memory card: which
// dictionaries it offers, what a row says, and that an edit made on screen is
// the file on the card a second later.
import 'dart:async';

import 'package:flipperlib/flipperlib.dart'
    show
        FlipperClient,
        FlipperConnectionState,
        FlipperMode,
        FlipperSessionBinding;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/app/routes.dart';
import 'package:qunleashed/components/hex_pad_key.dart';
import 'package:qunleashed/components/navigation.dart';
import 'package:qunleashed/pages/tools/key_dicts/key_dicts_page.dart';
import 'package:qunleashed/pages/tools/key_dicts/key_pad.dart';
import 'package:qunleashed/pages/tools/key_dicts/kinds.dart';
import 'package:qunleashed/services/guarded.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'key_dict_fakes.dart';
import 'view_size.dart';

/// A client the page only hears the link from: it is given its device
/// directly.
class _LinkClient implements FlipperClient {
  final _link = StreamController<FlipperConnectionState>.broadcast();

  @override
  Stream<FlipperConnectionState> get connectionStream => _link.stream;

  /// No Flipper, for a page that builds its own device.
  @override
  FlipperSessionBinding bindCurrentSession() =>
      const FlipperSessionBinding.unbound();

  /// Says the link changed, as the client does: [connected] in [mode] - RPC,
  /// so answering requests, unless a test says otherwise - or gone.
  void announce({
    required bool connected,
    FlipperMode mode = FlipperMode.rpc,
  }) => _link.add(
    FlipperConnectionState(
      mode: connected ? mode : FlipperMode.disconnected,
      device: null,
      connected: connected,
    ),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _mfc = KeyDictKind.mfClassic.paths;
final _t5577 = KeyDictKind.t5577.paths;
final _ulcSystem = KeyDictKind.mfUltralightC.paths.system;
const _ulcBuiltIn = '49454D4B41455242214E4143554F5946';

const _a = 'A0A1A2A3A4A5';
const _b = 'B0B1B2B3B4B5';
const _c = 'C0C1C2C3C4C5';

const _aShown = 'A0A1 A2A3 A4A5';
const _bShown = 'B0B1 B2B3 B4B5';
const _cShown = 'C0C1 C2C3 C4C5';

const _reloaded =
    'This dictionary changed on the Flipper, so it was read again. Your '
    'changes since the last save were not saved.';

const _accent = Color(0xFFFF8A00);

Widget _app(Widget home, {Brightness brightness = Brightness.dark}) =>
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      theme: buildAppTheme(brightness, _accent),
      home: home,
    );

Widget _page(FakeKeyDictDevice device, {_LinkClient? client, String? open}) =>
    KeyDictsPage(
      client: client ?? _LinkClient(),
      open: open,
      device: device,
      cache: FakeBuiltInCache(),
    );

Future<void> _pump(
  WidgetTester tester,
  FakeKeyDictDevice device, {
  _LinkClient? client,
}) async {
  await tester.pumpWidget(_app(_page(device, client: client)));
  await tester.pump();
}

/// Has the link go, or come back, as the device and the client both see it.
Future<void> _setLink(
  WidgetTester tester,
  FakeKeyDictDevice device,
  _LinkClient client, {
  required bool connected,
}) async {
  device.alive = connected;
  client.announce(connected: connected);
  await tester.pump();
  await tester.pump();
}

/// The tool one screen in, as it is reached from the tools list, so that it
/// has somewhere to go back to.
Future<void> _pumpBehind(
  WidgetTester tester,
  FakeKeyDictDevice device, {
  String? open,
  _LinkClient? client,
}) async {
  await tester.pumpWidget(
    _app(
      Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => _page(device, open: open, client: client),
              ),
            ),
            child: const Text('tools'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('tools'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _open(WidgetTester tester, String title) async {
  await tester.tap(find.text(title));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _back(WidgetTester tester) async {
  await tester.pageBack();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

/// Swipes a row away, through the slide and the row closing up:
/// Dismissible calls back after both.
Future<void> _swipe(WidgetTester tester, Finder row) async {
  await tester.drag(row, const Offset(-600, 0));
  await _pumpSteps(tester, 8, const Duration(milliseconds: 100));
}

/// Pumps [count] frames [step] apart. One long pump is one frame: a timer
/// that fires inside it shows only in the next, and an animation it starts
/// has not moved - a bar that timed out would still be up, and tappable.
Future<void> _pumpSteps(WidgetTester tester, int count, Duration step) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

Future<void> _moveToTop(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.more_vert).last);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Move to top'));
  await tester.pump();
}

/// The key sheet's hex pad key for [digit], one of 0-9 and A-F.
Finder _padKey(String digit) {
  final value = int.parse(digit, radix: 16);
  return find.byWidgetPredicate(
    (widget) => widget is HexPadKey && widget.value == value,
  );
}

/// Types [digits] on the key sheet's hex pad, a press for each.
Future<void> _typeOnPad(WidgetTester tester, String digits) async {
  for (final digit in digits.split('')) {
    await tester.tap(_padKey(digit));
  }
  await tester.pump();
}

/// The key sheet's cell for digit [index].
Finder _cell(int index) => find
    .descendant(
      of: find.byType(KeyCellsView),
      matching: find.byType(GestureDetector),
    )
    .at(index);

/// Types [key] over the key the edit sheet opened with, from its first cell.
Future<void> _retypeOnPad(WidgetTester tester, String key) async {
  await tester.tap(_cell(0));
  await _typeOnPad(tester, key);
}

/// Has the clipboard hold [text], or no text for null, and returns how many
/// times it was read.
///
/// [refused] is a paste the user did not allow, the way iOS answers it: no
/// text, though the clipboard holds some. [fails] has the platform throw.
ValueNotifier<int> _clipboard(
  WidgetTester tester,
  String? text, {
  bool refused = false,
  bool fails = false,
}) {
  final reads = ValueNotifier(0);
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (fails && call.method.startsWith('Clipboard.')) {
      throw PlatformException(code: 'clipboard', message: 'no access');
    }
    switch (call.method) {
      case 'Clipboard.getData':
        reads.value++;
        return refused || text == null ? null : {'text': text};
      case 'Clipboard.hasStrings':
        return {'value': refused || text != null};
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return reads;
}

/// Presses the hex pad's Paste with the clipboard as [_clipboard] sets it.
Future<void> _pasteOnPad(
  WidgetTester tester,
  String? text, {
  bool refused = false,
  bool fails = false,
}) async {
  _clipboard(tester, text, refused: refused, fails: fails);
  await tester.tap(find.byTooltip('Paste'));
  await tester.pump();
}

/// Puts the keyboard on the pad key [key] is, or is inside, as Tab would.
Future<void> _focusPadKey(WidgetTester tester, Finder key) async {
  // The InkWell's own focus is above what it draws.
  final inkWell = find.descendant(of: key, matching: find.byType(InkWell));
  final node = Focus.of(
    tester.element(
      find.descendant(of: inkWell, matching: find.byType(Container)).first,
    ),
  );
  node.requestFocus();
  await tester.pump();
  expect(primaryFocus, node);
}

/// Opens the key sheet's Edit on row [row] of the user list.
Future<void> _openEdit(WidgetTester tester, int row) async {
  await tester.tap(find.byIcon(Icons.more_vert).at(row));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Edit'));
  await tester.pumpAndSettle();
}

/// Taps [finder] after scrolling it into view, for a sheet taller than the
/// screen.
Future<void> _tapInView(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
}

const _onPadPlatforms = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

FilledButton _button(WidgetTester tester, String label) =>
    tester.widget<FilledButton>(find.widgetWithText(FilledButton, label));

void main() {
  // The clean-up's choice is read when its dialog opens.
  setUp(() => SharedPreferences.setMockInitialValues(const {}));

  testWidgets('offers the dictionaries this Flipper has, with their size', (
    tester,
  ) async {
    await _pump(
      tester,
      FakeKeyDictDevice({
        _mfc.user: '$_a\n$_b\n',
        _mfc.system: '$_a\n',
        _t5577.system: '51243648\n',
      }),
    );

    expect(find.text('MIFARE Classic'), findsOneWidget);
    expect(find.text('T5577 passwords'), findsOneWidget);
    expect(find.text('MIFARE Plus'), findsNothing, reason: 'not on the card');
    expect(find.textContaining('2 in the user dictionary'), findsOneWidget);
    expect(find.textContaining('User dictionary is empty'), findsOneWidget);
  });

  testWidgets('finds a dictionary whose name is listed in capitals', (
    tester,
  ) async {
    // On the card's FAT it is the same file, and the list reads it as such.
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n'})
      ..listedAs[_mfc.user] = _mfc.user.toUpperCase();
    await _pump(tester, device);

    expect(find.text('MIFARE Classic'), findsOneWidget);
    expect(find.textContaining('1 in the user dictionary'), findsOneWidget);
    expect(device.count('files'), 2, reason: 'each folder listed once');
  });

  testWidgets('a key also in the system dictionary says so; a bad line says '
      'why', (tester) async {
    await _pump(
      tester,
      FakeKeyDictDevice({
        _mfc.user: '$_a\n$_b\n  BAD\n',
        _mfc.system: '# stock\n$_a\n',
      }),
    );
    await _open(tester, 'MIFARE Classic');

    expect(find.text('A0A1 A2A3 A4A5'), findsOneWidget);
    expect(find.text('B0B1 B2B3 B4B5'), findsOneWidget);
    expect(
      find.text('also in system dictionary'),
      findsOneWidget,
      reason: 'A, not B',
    );
    expect(find.text('The Flipper skips this line'), findsOneWidget);
    expect(find.text('User · 3'), findsOneWidget);
    expect(find.text('System · 1'), findsOneWidget);
  });

  testWidgets(
    'a key added on screen is at the end of the file a second later',
    (tester) async {
      final device = FakeKeyDictDevice({_mfc.user: '$_a\n'});
      await _pump(tester, device);
      await _open(tester, 'MIFARE Classic');

      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      await _typeOnPad(tester, _b);
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      // Not pumpAndSettle: the "Saving…" spinner never settles, and settling
      // would run the save's own timer out.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('B0B1 B2B3 B4B5'), findsOneWidget);
      expect(device.count('replace'), 0, reason: 'not yet');

      await tester.pump(const Duration(milliseconds: 600));
      expect(device.text(_mfc.user), '$_a\n$_b\n');
      expect(find.byTooltip('Saved on the Flipper'), findsOneWidget);
    },
  );

  testWidgets('a key added "At the top" goes first', (tester) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');

    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();
    await _typeOnPad(tester, _b);
    await tester.tap(find.text('At the top'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(device.text(_mfc.user), '$_b\n$_a\n');
  });

  testWidgets('a key already in the list cannot be added twice', (
    tester,
  ) async {
    await _pump(tester, FakeKeyDictDevice({_mfc.user: '$_a\n'}));
    await _open(tester, 'MIFARE Classic');

    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();
    await _typeOnPad(tester, _a);
    await tester.pump();

    expect(find.text('Already in the user dictionary'), findsOneWidget);
    final add = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Add'),
    );
    expect(add.onPressed, isNull);

    // Settled: a sheet Enter closed would still be on screen a frame later,
    // on its way out.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Add a key'), findsOneWidget, reason: 'nor by Enter');
  });

  testWidgets('an edit cannot make a key into one the list already has, by '
      'Save or by Enter', (tester) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');
    await _openEdit(tester, 0);

    await _retypeOnPad(tester, _b);
    expect(find.text('Already in the user dictionary'), findsOneWidget);
    expect(_button(tester, 'Save').onPressed, isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Already in the user dictionary'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    expect(device.text(_mfc.user), '$_a\n$_b\n');
  });

  group('on a phone', () {
    testWidgets(
      'a key is typed on the hex pad, and Add waits for its last digit',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final device = FakeKeyDictDevice({
          _mfc.user: '$_a\n',
          _mfc.system: '$_b\n',
        });
        await _pump(tester, device);
        await _open(tester, 'MIFARE Classic');
        await tester.tap(find.byTooltip('Add'));
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.byType(TextField),
          ),
          findsNothing,
          reason: 'no field, so no keyboard',
        );
        expect(
          find.descendant(of: _padKey('A'), matching: find.text('A')),
          findsOneWidget,
        );
        expect(find.textContaining('In the file'), findsNothing);
        await _typeOnPad(tester, _b.substring(0, 11));
        expect(find.text('11 of 12 digits'), findsOneWidget);
        expect(
          tester.getSemantics(find.byType(KeyCellsView)).value,
          'B0B1B2B3B4B·',
        );
        expect(_button(tester, 'Add').onPressed, isNull);

        await _typeOnPad(tester, '5');
        expect(
          find.text(
            'Also in the system dictionary. The user dictionary is tried '
            'first.',
          ),
          findsOneWidget,
        );
        expect(_button(tester, 'Add').onPressed, isNotNull);
        await tester.tap(find.widgetWithText(FilledButton, 'Add'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));

        expect(device.text(_mfc.user), '$_a\n$_b\n');
        semantics.dispose();
      },
      variant: _onPadPlatforms,
    );

    testWidgets('a pasted key goes in whole, written any usual way', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_mfc.user: '$_a\n'});
      await _pump(tester, device);
      await _open(tester, 'MIFARE Classic');
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();

      await _pasteOnPad(tester, ' b0:b1:b2 b3-b4b5\n');
      expect(find.text('12 of 12 digits'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(device.text(_mfc.user), '$_a\n$_b\n');
    });

    testWidgets('a paste that is not one key says so, and keeps what was '
        'typed', (tester) async {
      await _pump(tester, FakeKeyDictDevice({_mfc.user: '$_a\n'}));
      await _open(tester, 'MIFARE Classic');
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      await _typeOnPad(tester, 'B0');

      // Filtered to its hex this is a key, EAFFFFFFFFFF - the "e" of "Key"
      // and the "A" are hex too. Read whole it is not one.
      await _pasteOnPad(tester, 'Key A: FFFFFFFFFF');
      expect(find.text('No 12-digit key on the clipboard'), findsOneWidget);
      expect(find.text('2 of 12 digits'), findsOneWidget);

      await _typeOnPad(tester, 'B');
      expect(find.text('No 12-digit key on the clipboard'), findsNothing);
      expect(find.text('3 of 12 digits'), findsOneWidget);

      await _pasteOnPad(tester, null);
      expect(
        find.text('No 12-digit key on the clipboard'),
        findsOneWidget,
        reason: 'an empty clipboard holds no key either',
      );

      await _pasteOnPad(tester, _b);
      expect(find.text('No 12-digit key on the clipboard'), findsNothing);
      expect(find.text('12 of 12 digits'), findsOneWidget);
    });

    testWidgets('a paste the clipboard would not give says so, not that it '
        'holds no key', (tester) async {
      await _pump(tester, FakeKeyDictDevice({_mfc.user: '$_a\n'}));
      await _open(tester, 'MIFARE Classic');
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      await _typeOnPad(tester, 'B0');
      // A clipboard the platform will not give is no bug of the app's: a
      // refusal is no error at all, and a throw is logged where _paste
      // catches it, not handed to guarded as a failure.
      final failures = <String>[];
      guardedFailureSink = (what, verb, error, stack) => failures.add(what);
      addTearDown(() => guardedFailureSink = null);

      await _pasteOnPad(tester, _b, refused: true);
      expect(find.text('Could not read the clipboard'), findsOneWidget);

      await _typeOnPad(tester, 'B');
      await _pasteOnPad(tester, _b, fails: true);
      expect(find.text('Could not read the clipboard'), findsOneWidget);
      expect(find.text('3 of 12 digits'), findsOneWidget);
      expect(failures, isEmpty);
    });

    testWidgets('digits typed while a paste waits for the clipboard stay', (
      tester,
    ) async {
      await _pump(tester, FakeKeyDictDevice({_mfc.user: '$_a\n'}));
      await _open(tester, 'MIFARE Classic');
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      final answer = Completer<Object?>();
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async =>
            call.method == 'Clipboard.getData' ? answer.future : null,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      await tester.tap(find.byTooltip('Paste'));
      await tester.pump();
      await _typeOnPad(tester, 'C');
      answer.complete({'text': _b});
      await tester.pump();

      expect(find.text('1 of 12 digits'), findsOneWidget);
      expect(find.text('No 12-digit key on the clipboard'), findsNothing);
    });

    testWidgets('a digit fixed in the middle of a key leaves the others where '
        'they were', (tester) async {
      final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
      await _pump(tester, device);
      await _open(tester, 'MIFARE Classic');
      await _openEdit(tester, 0);
      expect(find.textContaining('In the file'), findsNothing);

      await tester.tap(_cell(3));
      await _typeOnPad(tester, 'F');
      await tester.tap(find.byTooltip('Clear the digit before'));
      await tester.pump();
      expect(find.text('11 of 12 digits'), findsOneWidget);
      expect(_button(tester, 'Save').onPressed, isNull, reason: 'a gap');

      await _typeOnPad(tester, 'E');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));

      expect(device.text(_mfc.user), 'A0AEA2A3A4A5\n$_b\n');
    });

    testWidgets('an edit opens past the last digit, and the arrows move one '
        'digit, stopping at the ends', (tester) async {
      final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
      await _pump(tester, device);
      await _open(tester, 'MIFARE Classic');
      await _openEdit(tester, 0);

      await _typeOnPad(tester, 'F');
      expect(find.text('12 of 12 digits'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear the digit before'));
      await tester.pump();
      expect(find.text('11 of 12 digits'), findsOneWidget);
      await _typeOnPad(tester, 'F');

      for (var i = 0; i < 13; i++) {
        await tester.tap(find.byTooltip('Previous digit'));
      }
      await _typeOnPad(tester, 'B');
      await tester.tap(find.byTooltip('Next digit'));
      await _typeOnPad(tester, 'C');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));

      expect(device.text(_mfc.user), 'B0C1A2A3A4AF\n$_b\n');
    });

    testWidgets('a line that is not a key is shown while it is edited, its '
        'digits already in', (tester) async {
      final device = FakeKeyDictDevice({_mfc.user: '$_a\nB0B1B2B3B4B\n'});
      await _pump(tester, device);
      await _open(tester, 'MIFARE Classic');
      await _openEdit(tester, 1);

      expect(find.text('In the file: B0B1B2B3B4B'), findsOneWidget);
      expect(find.text('11 of 12 digits'), findsOneWidget);
      await _typeOnPad(tester, '5');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));

      expect(device.text(_mfc.user), '$_a\n$_b\n');
    });

    testWidgets('a hardware keyboard types and moves in the cells, and Enter '
        'adds', (tester) async {
      final device = FakeKeyDictDevice({_t5577.system: '51243648\n'});
      await _pump(tester, device);
      await _open(tester, 'T5577 passwords');
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();

      for (final key in [
        LogicalKeyboardKey.keyA,
        LogicalKeyboardKey.keyB,
        LogicalKeyboardKey.keyX,
        LogicalKeyboardKey.digit1,
        LogicalKeyboardKey.digit2,
        LogicalKeyboardKey.backspace,
        LogicalKeyboardKey.digit3,
        LogicalKeyboardKey.arrowLeft,
        LogicalKeyboardKey.arrowLeft,
        LogicalKeyboardKey.digit9,
        LogicalKeyboardKey.arrowRight,
      ]) {
        await tester.sendKeyEvent(key);
      }
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(find.text('4 of 8 digits'), findsOneWidget, reason: 'AB93');

      // No pump between the last digit and Enter: one frame.
      for (final key in [
        LogicalKeyboardKey.keyC,
        LogicalKeyboardKey.keyD,
        LogicalKeyboardKey.keyE,
        LogicalKeyboardKey.keyF,
        LogicalKeyboardKey.enter,
      ]) {
        await tester.sendKeyEvent(key);
      }
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(device.text(_t5577.user), 'AB93CDEF\n');
    });

    testWidgets('Ctrl+V pastes once however long it is held, and numpad Enter '
        'adds', (tester) async {
      await _pump(tester, FakeKeyDictDevice({_mfc.user: '$_a\n'}));
      await _open(tester, 'MIFARE Classic');
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      final reads = _clipboard(tester, _b);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      expect(reads.value, 1);
      expect(find.text('12 of 12 digits'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.numpadEnter);
      await tester.pumpAndSettle();
      expect(find.text('Add a key'), findsNothing, reason: 'numpad Enter adds');
    });

    testWidgets('on iOS Cmd+V pastes, and Cmd+A is not a digit', (
      tester,
    ) async {
      await _pump(tester, FakeKeyDictDevice({_mfc.user: '$_a\n'}));
      await _open(tester, 'MIFARE Classic');
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      _clipboard(tester, _b);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.pump();
      expect(find.text('0 of 12 digits'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();
      expect(find.text('12 of 12 digits'), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('after Tab, a tap on a cell gives the keyboard back to the '
        'cells', (tester) async {
      await _pump(tester, FakeKeyDictDevice({_mfc.user: '$_a\n'}));
      await _open(tester, 'MIFARE Classic');
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.pump();
      expect(
        find.text('1 of 12 digits'),
        findsOneWidget,
        reason: 'on a button',
      );

      await tester.tap(_cell(1));
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.pump();
      expect(find.text('2 of 12 digits'), findsOneWidget);
    });

    testWidgets('after Tab, Paste gives the keyboard back to the cells, so '
        'Enter saves rather than cancels', (tester) async {
      final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
      await _pump(tester, device);
      await _open(tester, 'MIFARE Classic');
      await _openEdit(tester, 0);

      // In Edit, Tab from the cells lands on Cancel.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await _pasteOnPad(tester, 'C0C1C2C3C4C5');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));

      expect(device.text(_mfc.user), 'C0C1C2C3C4C5\n$_b\n');
    });

    testWidgets('after Tab, a touch anywhere on the sheet gives the keyboard '
        'back to the cells, so Enter adds', (tester) async {
      final device = FakeKeyDictDevice({_mfc.user: '$_a\n'});
      await _pump(tester, device);
      await _open(tester, 'MIFARE Classic');
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      await _typeOnPad(tester, _b);

      // Past both choices, onto Cancel; then a tap on the choice already
      // made, which changes nothing and so calls nothing back.
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      }
      await tester.tap(find.text('At the bottom'));
      await tester.pump();
      expect(primaryFocus?.debugLabel, 'key cells');

      // And the sheet's margin beside the cells, where nothing is drawn.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(primaryFocus?.debugLabel, isNot('key cells'));
      final cells = tester.getRect(find.byType(KeyCellsView));
      await tester.tapAt(cells.centerLeft - const Offset(10, 0));
      await tester.pump();
      expect(primaryFocus?.debugLabel, 'key cells');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));

      expect(device.text(_mfc.user), '$_a\n$_b\n');
    });

    testWidgets('a pad key or a choice pressed from the keyboard gives it back '
        'to the cells', (tester) async {
      final device = FakeKeyDictDevice({_mfc.user: '$_a\n'});
      await _pump(tester, device);
      await _open(tester, 'MIFARE Classic');
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      _clipboard(tester, _b);

      await _focusPadKey(tester, _padKey('C'));
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
      await tester.pump();
      expect(find.text('2 of 12 digits'), findsOneWidget, reason: 'CD');

      await _focusPadKey(tester, find.byTooltip('Paste'));
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump();
      expect(find.text('11 of 12 digits'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit5);

      // One Tab from the cells is the first choice, the top.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));

      expect(device.text(_mfc.user), '$_b\n$_a\n');
    });

    testWidgets('Up and Down move a row, and keep the keyboard on the cells', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
      await _pump(tester, device);
      await _open(tester, 'MIFARE Classic');
      await _openEdit(tester, 0);

      // One row: Up is the first cell, Down past the last.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));

      expect(device.text(_mfc.user), 'C0A1A2A3A4AD\n$_b\n');
    });

    testWidgets('a 32-digit key is rows of eight cells, each one the digit it '
        'shows', (tester) async {
      sizeView(tester, const Size(360, 760));
      final device = FakeKeyDictDevice({_ulcSystem: '$_ulcBuiltIn\n'});
      await _pump(tester, device);
      await _open(tester, 'MIFARE Ultralight C');
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();

      final first = tester.getRect(_cell(0));
      expect(first.width, greaterThan(30), reason: 'wide enough to tap');
      expect(tester.getRect(_cell(7)).top, first.top);
      expect(tester.getRect(_cell(8)).top, greaterThan(first.bottom));

      await _typeOnPad(tester, '00112233445566778899AABBCCDDEEFF');
      expect(
        find.descendant(of: _cell(20), matching: find.text('A')),
        findsOneWidget,
      );
      await tester.tap(_cell(20));
      await _typeOnPad(tester, '7');
      // From cell 21 a row up is cell 13; the 5 typed there moves on to 14,
      // and a row down from it is cell 22.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit5);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(
        device.text(KeyDictKind.mfUltralightC.paths.user),
        '001122334455657788997A0BCCDDEEFF\n',
      );
    });

    testWidgets('on a phone held sideways the sheet scrolls to the pad and '
        'back', (tester) async {
      sizeView(tester, const Size(760, 360));
      final device = FakeKeyDictDevice({_ulcSystem: '$_ulcBuiltIn\n'});
      await _pump(tester, device);
      await _open(tester, 'MIFARE Ultralight C');
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();

      for (final digit in '0123456789ABCDEF0123456789ABCDEF'.split('')) {
        await _tapInView(tester, _padKey(digit));
      }
      await _tapInView(tester, find.widgetWithText(FilledButton, 'Add'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(
        device.text(KeyDictKind.mfUltralightC.paths.user),
        '0123456789ABCDEF0123456789ABCDEF\n',
      );
    });
  });

  testWidgets(
    'on a desktop the key is a text field, read past separators and case',
    (tester) async {
      final device = FakeKeyDictDevice({_mfc.user: '$_a\n'});
      await _pump(tester, device);
      await _open(tester, 'MIFARE Classic');
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      expect(find.byType(KeyPad), findsNothing);
      final field = find.byType(TextField).last;

      await tester.enterText(field, 'b0b1g');
      await tester.pump();
      expect(find.text('Only 0-9 and A-F'), findsOneWidget);
      await tester.enterText(field, '${_b}0');
      await tester.pump();
      expect(find.text('Too long: a key has 12 digits'), findsOneWidget);

      await tester.enterText(field, _a.toLowerCase());
      await tester.pump();
      expect(find.text('Already in the user dictionary'), findsOneWidget);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('Add a key'), findsOneWidget, reason: 'nor by Enter');

      await tester.enterText(field, 'b0:b1:b2 b3-b4b5');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(device.text(_mfc.user), '$_a\n$_b\n');
    },
    variant: TargetPlatformVariant.desktop(),
  );

  testWidgets('a swipe deletes, and Undo puts it back', (tester) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');

    await _swipe(tester, find.text(_aShown));
    expect(find.text(_aShown), findsNothing);
    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.text('Deleted $_aShown'),
      ),
      findsOneWidget,
    );

    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.byIcon(Icons.undo_rounded),
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('Undo'));
    await tester.pump();
    expect(find.text(_aShown), findsOneWidget);
    await _pumpSteps(tester, 3, const Duration(milliseconds: 100));
    expect(find.text('Undo'), findsNothing, reason: 'the bar closes on it');

    await tester.pump(const Duration(seconds: 6));
    expect(
      device.count('replace'),
      0,
      reason: 'deleted and restored inside one burst: nothing to write',
    );
  });

  testWidgets('the Undo button is the accent in light mode too', (
    tester,
  ) async {
    // Where the bar's own button theme would make it the scheme's blue.
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await tester.pumpWidget(_app(_page(device), brightness: Brightness.light));
    await tester.pump();
    await _open(tester, 'MIFARE Classic');

    await _swipe(tester, find.text(_aShown));

    expect(
      tester.renderObject<RenderParagraph>(find.text('Undo')).text.style?.color,
      _accent,
    );
    expect(
      IconTheme.of(tester.element(find.byIcon(Icons.undo_rounded))).color,
      _accent,
    );
  });

  testWidgets('the Undo bar goes by itself, and the key stays deleted', (
    tester,
  ) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');

    await _swipe(tester, find.text(_aShown));
    expect(find.text('Undo'), findsOneWidget);
    // The five seconds start once the bar is up, and then it slides out.
    await _pumpSteps(tester, 7, const Duration(seconds: 1));

    expect(find.text('Undo'), findsNothing);
    expect(device.text(_mfc.user), '$_b\n');
  });

  testWidgets('to a screen reader the Undo bar stays until it is used', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(accessibleNavigation: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');

    await _swipe(tester, find.text(_aShown));
    await _pumpSteps(tester, 10, const Duration(seconds: 1));

    expect(find.text('Undo'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pump();
    expect(find.text(_aShown), findsOneWidget);
  });

  testWidgets('Undo after the delete was saved writes the key back', (
    tester,
  ) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');

    await _swipe(tester, find.text(_aShown));
    await _pumpSteps(tester, 3, const Duration(seconds: 1));
    expect(device.text(_mfc.user), '$_b\n', reason: 'the delete is saved');
    expect(find.text('Undo'), findsOneWidget, reason: 'still up');

    await tester.tap(find.text('Undo'));
    await tester.pump();
    expect(find.text(_aShown), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(device.text(_mfc.user), '$_a\n$_b\n');
    expect(find.byTooltip('Saved on the Flipper'), findsOneWidget);
  });

  testWidgets('the Undo bar goes once the list is read again under it', (
    tester,
  ) async {
    // Its Undo would do nothing: the reload brought the line back already,
    // the delete never having reached the Flipper.
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');

    await _swipe(tester, find.text(_aShown));
    expect(find.text('Undo'), findsOneWidget);
    device.writeBehind(_mfc.user, '$_a\n$_b\n$_c\n');
    await _pumpSteps(tester, 10, const Duration(milliseconds: 150));

    expect(find.text(_cShown), findsOneWidget, reason: 'read again');
    expect(find.text(_aShown), findsOneWidget, reason: 'and A with it');
    expect(find.text('Undo'), findsNothing);
  });

  testWidgets('Undo while the Flipper is away is saved once it is back', (
    tester,
  ) async {
    // Kept on purpose, see KeyDictController.connected: the bar was up
    // before the link went, and nothing the page offers then is withdrawn.
    final client = _LinkClient();
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pump(tester, device, client: client);
    await _open(tester, 'MIFARE Classic');

    await _swipe(tester, find.text(_aShown));
    await tester.pump(const Duration(seconds: 1));
    expect(device.text(_mfc.user), '$_b\n', reason: 'the delete is saved');
    await _setLink(tester, device, client, connected: false);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('OK'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.text('Undo'));
    await tester.pump();
    expect(find.text(_aShown), findsOneWidget);
    await _setLink(tester, device, client, connected: true);
    await tester.pump(const Duration(seconds: 2));

    expect(device.text(_mfc.user), '$_a\n$_b\n');
  });

  testWidgets('a second delete takes the first one\'s Undo, and its own '
      'puts back the second key', (tester) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');

    await _swipe(tester, find.text(_aShown));
    await _swipe(tester, find.text(_bShown));
    // The first bar slides out before the second slides in.
    await _pumpSteps(tester, 10, const Duration(milliseconds: 100));

    expect(find.text('Undo'), findsOneWidget);
    expect(find.text('Deleted $_bShown'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pump();

    expect(find.text(_bShown), findsOneWidget);
    expect(find.text(_aShown), findsNothing);
  });

  testWidgets('two rows swiped away together delete the two keys swiped', (
    tester,
  ) async {
    // Both rows slide and close up together, so both call back in the same
    // frame, before the list is built again: a row that named its key by its
    // place would take the one slid up into it.
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n$_c\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');

    await tester.drag(find.text(_aShown), const Offset(-600, 0));
    await tester.drag(find.text(_bShown), const Offset(-600, 0));
    await _pumpSteps(tester, 8, const Duration(milliseconds: 100));

    expect(find.text(_aShown), findsNothing);
    expect(find.text(_bShown), findsNothing);
    expect(find.text(_cShown), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    expect(device.text(_mfc.user), '$_c\n');
  });

  testWidgets('the Undo bar stays with its page', (tester) async {
    // Under the app's own messenger it would stay up on the page below, where
    // Undo would put a key back into a list nobody is looking at.
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');

    await _swipe(tester, find.text(_aShown));
    expect(find.text('Undo'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await _back(tester);

    expect(find.text('MIFARE Classic'), findsOneWidget, reason: 'the list');
    expect(find.text('Undo'), findsNothing);
  });

  testWidgets('a save the Flipper refuses is told, and the title bar '
      'retries it', (tester) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');
    device.failNext['replace ${_mfc.user}'] = noAnswer();
    final top = tester.getTopLeft(find.byType(TextField).first);

    await _moveToTop(tester);
    expect(find.byTooltip('Saving…'), findsOneWidget);
    expect(
      tester.getTopLeft(find.byType(TextField).first),
      top,
      reason: 'the status takes no room of its own: nothing moves',
    );
    await tester.pump(const Duration(seconds: 1));

    expect(
      find.textContaining('Not saved: the Flipper is busy'),
      findsOneWidget,
    );
    await tester.tap(find.byIcon(Icons.sync_problem));
    await tester.pump();
    expect(device.text(_mfc.user), '$_b\n$_a\n');
    expect(find.byTooltip('Saved on the Flipper'), findsOneWidget);
    // The notice runs out.
    await tester.pump(const Duration(seconds: 7));
  });

  testWidgets('a refused save is told once, not again with each change after '
      'it', (tester) async {
    final device = FakeKeyDictDevice({
      _mfc.user: '$_a\n$_b\n',
      _mfc.system: '$_c\n',
    });
    device.failNext['readLarge ${_mfc.system}'] = noAnswer();
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');
    device.failNext['replace ${_mfc.user}'] = noAnswer();
    await _moveToTop(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(
      find.textContaining('Not saved: the Flipper is busy'),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 7));

    // The system list read again: the controller changes, the save does not.
    await tester.tap(find.text('System'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(find.text(_cShown), findsOneWidget);
    expect(find.textContaining('Not saved: the Flipper is busy'), findsNothing);
  });

  testWidgets('a listing that fails says so, and leaves nothing uncaught', (
    tester,
  ) async {
    // Both folders are listed at once. Were the second awaited only after
    // the first, its failure would have no listener once the first threw.
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n'});
    device.failNext['files /ext/nfc/assets'] = noAnswer();
    device.failNext['files /ext/lfrfid/assets'] = noAnswer();
    await _pump(tester, device);

    expect(find.text('MIFARE Classic'), findsNothing);
    expect(
      find.text('Could not read the dictionaries from the Flipper.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a swipe on one of two copies of a key deletes that copy', (
    tester,
  ) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_a\n$_b\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');
    expect(find.text(_aShown), findsNWidgets(2));

    await _swipe(tester, find.text(_aShown).first);
    expect(tester.takeException(), isNull);
    expect(find.text(_aShown), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    expect(device.text(_mfc.user), '$_a\n$_b\n');
  });

  testWidgets('a swipe under a search deletes the row swiped', (tester) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n$_c\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');

    await tester.enterText(find.byType(TextField).first, 'c0:c1');
    await tester.pump();
    expect(find.text(_aShown), findsNothing);

    await _swipe(tester, find.text(_cShown));
    await tester.pump(const Duration(seconds: 1));
    expect(device.text(_mfc.user), '$_a\n$_b\n');
  });

  testWidgets('a row dragged down one place goes down one place', (
    tester,
  ) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n$_c\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');

    final step =
        tester.getCenter(find.text(_bShown)).dy -
        tester.getCenter(find.text(_aShown)).dy;
    final drag = await tester.startGesture(
      tester.getCenter(find.byIcon(Icons.drag_handle).first),
    );
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await drag.moveBy(Offset(0, step * 1.2 / 6));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await drag.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    await tester.pump(const Duration(seconds: 1));
    expect(device.text(_mfc.user), '$_b\n$_a\n$_c\n');
  });

  testWidgets('a system dictionary the Flipper has open says so, and Retry '
      'reads it', (tester) async {
    final device = FakeKeyDictDevice({
      _mfc.user: '$_a\n',
      _mfc.system: '$_b\n',
    });
    device.failNext['readLarge ${_mfc.system}'] = noAnswer();
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');

    await tester.tap(find.text('System'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      find.text(
        'The Flipper did not answer. If it is running an attack with this '
        'dictionary, retry once it is done.',
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(find.text(_bShown), findsOneWidget);
    expect(find.text('System · 1'), findsOneWidget);
  });

  testWidgets('a T5577 password is added as a password', (tester) async {
    final device = FakeKeyDictDevice({_t5577.system: '51243648\n'});
    await _pump(tester, device);
    await _open(tester, 'T5577 passwords');

    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();
    await _typeOnPad(tester, 'AABBCCDD');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(device.text(_t5577.user), 'AABBCCDD\n');
  });

  testWidgets('leaving saves a waiting change first, then goes', (
    tester,
  ) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pumpBehind(tester, device);
    await _open(tester, 'MIFARE Classic');
    await _moveToTop(tester);

    await _back(tester);
    expect(device.count('replace'), 0, reason: 'the second is not up yet');
    await tester.pageBack();
    await tester.pump();

    expect(device.text(_mfc.user), '$_b\n$_a\n');
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('tools'), findsOneWidget);
  });

  testWidgets('a waiting change whose save fails on the way out is asked '
      'about, not lost unseen', (tester) async {
    // Let go with the page, the save would fail where nobody could see it.
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pumpBehind(tester, device);
    await _open(tester, 'MIFARE Classic');
    await _moveToTop(tester);
    await _back(tester);
    device.failNext['replace ${_mfc.user}'] = noAnswer();

    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.text('Leave without saving?'), findsOneWidget);
    expect(device.text(_mfc.user), '$_a\n$_b\n');
  });

  testWidgets('leaving after a failed save asks; Stay stays, Leave goes', (
    tester,
  ) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pumpBehind(tester, device);
    await _open(tester, 'MIFARE Classic');
    device.failNext['replace ${_mfc.user}'] = noAnswer();
    await _moveToTop(tester);
    await tester.pump(const Duration(seconds: 1));
    await _back(tester);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Leave without saving?'), findsOneWidget);
    await tester.tap(find.text('Stay'));
    await tester.pumpAndSettle();
    expect(find.text('Key Dictionaries'), findsOneWidget);
    expect(find.text('tools'), findsNothing);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Leave'));
    await tester.pumpAndSettle();
    expect(find.text('tools'), findsOneWidget);
    expect(device.text(_mfc.user), '$_a\n$_b\n', reason: 'dropped, as said');
  });

  testWidgets('an edit saved after the list was read again under it is '
      'dropped, not written over another key', (tester) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');
    await _moveToTop(tester);

    // Edit row 1 - A, after the move - while that save is still waiting.
    await tester.tap(find.byIcon(Icons.more_vert).at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // The save finds the file changed, and reloads: row 1 is now another key.
    device.writeBehind(_mfc.user, '$_c\n$_b\n$_a\n');
    await tester.pump(const Duration(seconds: 1));

    await _retypeOnPad(tester, 'D0D1D2D3D4D5');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));

    expect(device.text(_mfc.user), '$_c\n$_b\n$_a\n');
    expect(find.text('D0D1 D2D3 D4D5'), findsNothing);
  });

  testWidgets('a key edited in place is the same row, saved', (tester) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');

    await tester.tap(find.byIcon(Icons.more_vert).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    final save = find.widgetWithText(FilledButton, 'Save');
    expect(
      tester.widget<FilledButton>(save).onPressed,
      isNotNull,
      reason: 'its own key is not a duplicate',
    );

    await _retypeOnPad(tester, 'D0D1D2D3D4D5');
    await tester.pump();
    await tester.tap(save);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));

    expect(device.text(_mfc.user), 'D0D1D2D3D4D5\n$_b\n');
  });

  testWidgets('a pull to refresh with a failed save keeps it', (tester) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');
    device.failNext['replace ${_mfc.user}'] = noAnswer();
    await _moveToTop(tester);
    await tester.pump(const Duration(seconds: 1));
    // The notice the failure raised runs out, so that the row's own line is
    // the one found below.
    await tester.pump(const Duration(seconds: 7));
    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final listed = device.count('files');

    await tester.fling(find.text('MIFARE Classic'), const Offset(0, 400), 1000);
    await _pumpSteps(tester, 10, const Duration(milliseconds: 100));

    expect(device.count('files'), listed, reason: 'not listed again');
    expect(find.textContaining('Not saved'), findsOneWidget);
  });

  testWidgets('a second Back while a save is out asks at once', (tester) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pumpBehind(tester, device);
    await _open(tester, 'MIFARE Classic');
    final hold = device.holdReplace = Completer<void>();
    await _moveToTop(tester);
    await tester.pump(const Duration(seconds: 1));
    await _back(tester);

    await tester.pageBack();
    await tester.pump();
    expect(find.text('Leave without saving?'), findsNothing, reason: 'waits');

    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Leave without saving?'), findsOneWidget);
    await tester.tap(find.text('Leave'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('tools'), findsOneWidget);

    device.holdReplace = null;
    hold.complete();
    await tester.pump();
  });

  testWidgets('with no Flipper connected it says so, and lists once one is', (
    tester,
  ) async {
    final client = _LinkClient();
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n'})..alive = false;
    await _pump(tester, device, client: client);

    expect(find.text('No Flipper connected'), findsOneWidget);
    expect(find.text('Connect'), findsOneWidget);
    expect(find.textContaining('disconnected'), findsNothing);
    expect(device.count('files'), 0, reason: 'nothing to ask');

    // Connected, and not answering requests yet.
    device.alive = true;
    client.announce(connected: true, mode: FlipperMode.cli);
    await tester.pump();
    await tester.pump();
    expect(device.count('files'), 0, reason: 'not before it answers');

    await _setLink(tester, device, client, connected: true);
    expect(find.text('MIFARE Classic'), findsOneWidget);
    expect(find.text('No Flipper connected'), findsNothing);
  });

  testWidgets('a listing the link drops under says so, and lists again once '
      'it is back', (tester) async {
    final client = _LinkClient();
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n'});
    device.onCall = (op, _) {
      if (op == 'files') device.alive = false;
    };
    await _pump(tester, device, client: client);

    expect(
      find.text(
        'The Flipper was disconnected. This is read again once it is back.',
      ),
      findsOneWidget,
    );

    device.onCall = null;
    await _setLink(tester, device, client, connected: true);
    expect(find.text('MIFARE Classic'), findsOneWidget);
  });

  testWidgets('the Flipper going while a dictionary is open says so, takes '
      'no edits, and saves the waiting one once it is back', (tester) async {
    final client = _LinkClient();
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pump(tester, device, client: client);
    await _open(tester, 'MIFARE Classic');
    await _moveToTop(tester);

    await _setLink(tester, device, client, connected: false);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Flipper disconnected'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Flipper disconnected'), findsNothing);

    expect(find.byTooltip('Add'), findsNothing);
    expect(find.byIcon(Icons.drag_handle), findsNothing);
    expect(find.byTooltip('Flipper disconnected'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(device.text(_mfc.user), '$_a\n$_b\n', reason: 'nowhere to save');

    await _setLink(tester, device, client, connected: true);
    expect(device.text(_mfc.user), '$_b\n$_a\n');
    expect(find.byTooltip('Saved on the Flipper'), findsOneWidget);
    expect(find.byTooltip('Add'), findsOneWidget);
  });

  testWidgets('the dialog saying the Flipper went closes itself when it is '
      'back', (tester) async {
    final client = _LinkClient();
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n'});
    await _pump(tester, device, client: client);
    await _open(tester, 'MIFARE Classic');

    await _setLink(tester, device, client, connected: false);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Flipper disconnected'), findsOneWidget);

    await _setLink(tester, device, client, connected: true);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Flipper disconnected'), findsNothing);
    expect(find.text('User · 1'), findsOneWidget, reason: 'still on the page');
  });

  testWidgets('the info button explains the two dictionaries', (tester) async {
    await _pump(tester, FakeKeyDictDevice({_mfc.user: '$_a\n'}));

    await tester.tap(find.byTooltip('How dictionaries work'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('it tries the user dictionary first'),
      findsOneWidget,
    );
    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('it tries the user dictionary first'),
      findsNothing,
    );
  });

  testWidgets('a dictionary file opened alone is its page, on the tab of '
      'that file, and the others are not read', (tester) async {
    final device = FakeKeyDictDevice({
      _mfc.user: '$_a\n',
      _mfc.system: '$_b\n',
      _t5577.user: 'AABBCCDD\n',
    });
    await tester.pumpWidget(_app(_page(device, open: _mfc.system)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('MIFARE Classic'), findsOneWidget, reason: 'its title');
    expect(find.text(_bShown), findsOneWidget, reason: 'the System tab');
    expect(find.text('T5577 passwords'), findsNothing);
    expect(device.countOf('read', _t5577.user), 0);
  });

  testWidgets('leaving a dictionary opened alone saves its change, then '
      'leaves the tool', (tester) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pumpBehind(tester, device, open: _mfc.user.toUpperCase());
    expect(find.text(_aShown), findsOneWidget, reason: 'the User tab');
    await _moveToTop(tester);

    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(device.text(_mfc.user), '$_b\n$_a\n');
    expect(find.text('tools'), findsOneWidget);
    expect(find.text('Key Dictionaries'), findsNothing, reason: 'no overview');
  });

  testWidgets('clean up takes the duplicates by default, says how many, and '
      'keeps what was chosen', (tester) async {
    final device = FakeKeyDictDevice({
      _mfc.user: '$_a\n$_b\n$_a\n$_c\n',
      _mfc.system: '$_c\n',
    });
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');

    Finder option(String title) => find.widgetWithText(CheckboxListTile, title);
    bool ticked(String title) =>
        tester.widget<CheckboxListTile>(option(title)).value!;
    final confirm = find.widgetWithText(TextButton, 'Clean up');

    await tester.tap(find.byTooltip('Clean up'));
    await tester.pumpAndSettle();
    expect(ticked('Duplicates'), isTrue);
    expect(ticked('Also in the system dictionary'), isFalse);
    await tester.tap(confirm);
    await tester.pump();
    expect(find.text('Deleted 1 duplicate'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(device.text(_mfc.user), '$_a\n$_b\n$_c\n');

    await tester.tap(find.byTooltip('Clean up'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(option('Also in the system dictionary'));
    await tester.pump();
    await tester.tap(confirm);
    await tester.pump();
    expect(
      find.text('Deleted 1 key also in the system dictionary'),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 1));
    expect(device.text(_mfc.user), '$_a\n$_b\n');

    await tester.tap(find.byTooltip('Clean up'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(ticked('Also in the system dictionary'), isTrue, reason: 'kept');
    expect(
      tester.widget<TextButton>(confirm).onPressed,
      isNull,
      reason: 'nothing left to take',
    );
    await tester.tap(find.text('Cancel'));
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('a second visit still says when the Flipper goes', (
    tester,
  ) async {
    // On a second visit the system list is read already, so the drop is the
    // first thing the page hears.
    final client = _LinkClient();
    final device = FakeKeyDictDevice({
      _mfc.user: '$_a\n',
      _mfc.system: '$_b\n',
    });
    await _pump(tester, device, client: client);
    await _open(tester, 'MIFARE Classic');
    await _back(tester);
    await _open(tester, 'MIFARE Classic');

    await _setLink(tester, device, client, connected: false);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Flipper disconnected'), findsOneWidget);
  });

  testWidgets('the next drop is said again', (tester) async {
    final client = _LinkClient();
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n'});
    await _pump(tester, device, client: client);
    await _open(tester, 'MIFARE Classic');

    await _setLink(tester, device, client, connected: false);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('OK'));
    await tester.pump(const Duration(milliseconds: 300));
    await _setLink(tester, device, client, connected: true);
    await _setLink(tester, device, client, connected: false);
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Flipper disconnected'), findsOneWidget);
  });

  testWidgets('a sheet open when the Flipper goes is closed, and adds '
      'nothing', (tester) async {
    final client = _LinkClient();
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n'});
    await _pump(tester, device, client: client);
    await _open(tester, 'MIFARE Classic');
    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();
    expect(find.text('Add a key'), findsOneWidget);
    await _typeOnPad(tester, _b);
    await tester.pump();

    await _setLink(tester, device, client, connected: false);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Add a key'), findsNothing, reason: 'the sheet closed');
    await tester.tap(find.text('OK'));
    await tester.pump(const Duration(seconds: 1));

    expect(find.text(_bShown), findsNothing);
    expect(device.text(_mfc.user), '$_a\n');
  });

  testWidgets('the list keeps its place when the Flipper goes and comes '
      'back', (tester) async {
    final client = _LinkClient();
    final keys = [
      for (var i = 0; i < 40; i++)
        'A0A1A2A3A4${i.toRadixString(16).padLeft(2, '0').toUpperCase()}',
    ];
    final device = FakeKeyDictDevice({_mfc.user: '${keys.join('\n')}\n'});
    await _pump(tester, device, client: client);
    await _open(tester, 'MIFARE Classic');
    double offset() => tester
        .state<ScrollableState>(find.byType(Scrollable).last)
        .position
        .pixels;
    await tester.drag(find.text('A0A1 A2A3 A400'), const Offset(0, -600));
    await tester.pumpAndSettle();
    final scrolled = offset();
    expect(scrolled, greaterThan(0));

    await _setLink(tester, device, client, connected: false);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('OK'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(offset(), scrolled);
    await _setLink(tester, device, client, connected: true);
    await tester.pump(const Duration(milliseconds: 300));
    expect(offset(), scrolled);
  });

  testWidgets('a list read again under changes after its page was left says '
      'so on its row, once on opening, and is not called saved', (
    tester,
  ) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');
    await _moveToTop(tester);
    await _back(tester);
    // An app on the Flipper writes the file before the save goes out.
    device.writeBehind(_mfc.user, '$_c\n');
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(_reloaded), findsOneWidget, reason: 'the row');

    await _open(tester, 'MIFARE Classic');
    expect(find.text(_reloaded), findsOneWidget, reason: 'the notice');
    expect(find.byTooltip(_reloaded), findsOneWidget);
    expect(find.byTooltip('Saved on the Flipper'), findsNothing);
    expect(find.text(_cShown), findsOneWidget);
    await tester.pump(const Duration(seconds: 7));

    await _back(tester);
    await _open(tester, 'MIFARE Classic');
    expect(find.text(_reloaded), findsNothing, reason: 'told once');
    expect(find.byTooltip(_reloaded), findsOneWidget, reason: 'it lasts');
  });

  testWidgets('a list read again under changes while it is open says so', (
    tester,
  ) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');
    await _moveToTop(tester);
    device.writeBehind(_mfc.user, '$_c\n');
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    expect(find.text(_reloaded), findsOneWidget);
    expect(find.byTooltip(_reloaded), findsOneWidget);
    expect(find.text(_cShown), findsOneWidget);
    await tester.pump(const Duration(seconds: 7));
  });

  testWidgets('the link going while a dictionary page closes leaves the '
      'overview and what is under it', (tester) async {
    final client = _LinkClient();
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n'});
    await _pumpBehind(tester, device, client: client);
    await _open(tester, 'MIFARE Classic');
    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await _setLink(tester, device, client, connected: false);
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('Key Dictionaries'), findsOneWidget);
    expect(find.text('No Flipper connected'), findsOneWidget);
    expect(find.text('tools', skipOffstage: false), findsOneWidget);
    expect(find.text('Flipper disconnected'), findsNothing);
  });

  testWidgets('a second Back that leaves while the first waits leaves once', (
    tester,
  ) async {
    // The first Back's wait ends, with the save failed, while the tool is on
    // its way out: asking now would stand over what is left, and closing it
    // again would take every route under it.
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    device.failAtCheck[_mfc.user] = noAnswer();
    await _pumpBehind(tester, device, open: _mfc.user);
    device.holdReplace = Completer<void>();
    await _moveToTop(tester);
    await tester.pageBack();
    await tester.pump();
    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Leave'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    device.holdReplace!.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('tools'), findsOneWidget);
    expect(find.text('Leave without saving?'), findsNothing);
    await tester.pump(const Duration(seconds: 7));
  });

  testWidgets('the link going while a dictionary opened alone closes leaves '
      'what opened it', (tester) async {
    final client = _LinkClient();
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n'});
    await _pumpBehind(tester, device, open: _mfc.user, client: client);
    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await _setLink(tester, device, client, connected: false);
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('tools'), findsOneWidget);
    expect(find.text('Flipper disconnected'), findsNothing);
  });

  testWidgets('a listing the link drops before the session says so is told '
      'as the link going', (tester) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n'});
    device.failNext['files /ext/nfc/assets'] = const FakeLinkDrop();
    await _pump(tester, device);

    expect(
      find.text(
        'The Flipper was disconnected. This is read again once it is back.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('a listing the link drops under as it comes back lists again '
      'once it is over', (tester) async {
    // The event that would list again arrives while the listing is out.
    final client = _LinkClient();
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n'});
    device.failNext['files /ext/nfc/assets'] = const FakeLinkDrop();
    device.onCall = (op, _) {
      if (op != 'files') return;
      device.onCall = null;
      client.announce(connected: true);
    };
    await _pump(tester, device, client: client);
    await tester.pump();

    expect(find.text('MIFARE Classic'), findsOneWidget);
  });

  testWidgets('leaving a dictionary opened alone closes the tool, not a '
      'dialog over it', (tester) async {
    final client = _LinkClient();
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pumpBehind(tester, device, open: _mfc.user, client: client);
    device.holdReplace = Completer<void>();
    await _moveToTop(tester);
    await tester.pageBack();
    await tester.pump();

    // The link goes while the save is waited for, says so in a dialog, and
    // takes the save with it.
    await _setLink(tester, device, client, connected: false);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Flipper disconnected'), findsOneWidget);
    device.failAtCheck[_mfc.user] = const FakeLinkDrop();
    device.holdReplace!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Leave without saving?'), findsOneWidget);

    await tester.tap(find.text('Leave'));
    await tester.pumpAndSettle();
    expect(device.text(_mfc.user), '$_a\n$_b\n', reason: 'dropped, as said');
    expect(find.text('Flipper disconnected'), findsNothing);
    expect(find.text('tools'), findsOneWidget);
  });

  testWidgets('clean up counts the duplicates ticking would add', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(const {
      'key_dicts.clean_up_duplicates': false,
      'key_dicts.clean_up_in_system': true,
    });
    final device = FakeKeyDictDevice({
      _mfc.user: '$_a\n$_b\n$_a\n$_c\n$_c\n',
      _mfc.system: '$_c\n',
    });
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');
    Finder count(String option, String n) => find.descendant(
      of: find.widgetWithText(CheckboxListTile, option),
      matching: find.text(n),
    );

    await tester.tap(find.byTooltip('Clean up'));
    await tester.pumpAndSettle();
    // Both copies of C go as system keys already; only the second A is added.
    expect(count('Duplicates', '1'), findsOneWidget);
    expect(count('Also in the system dictionary', '2'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  testWidgets('clean up says when the system dictionary could not be read', (
    tester,
  ) async {
    final device = FakeKeyDictDevice({
      _mfc.user: '$_a\n',
      _mfc.system: '$_b\n',
    });
    device.failNext['md5 ${_mfc.system}'] = noAnswer();
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');

    await tester.tap(find.byTooltip('Clean up'));
    await tester.pumpAndSettle();
    final system = tester.widget<CheckboxListTile>(
      find.widgetWithText(CheckboxListTile, 'Also in the system dictionary'),
    );
    expect(system.onChanged, isNull);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text(
          'The Flipper did not answer. If it is running an attack with this '
          'dictionary, retry once it is done.',
        ),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  testWidgets('Files reaches a dictionary through the app route, on that '
      'file', (tester) async {
    registerAppRoutes();
    final client = _LinkClient();
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => openRoute<void>(
              context,
              AppRoute.keyDictionary,
              args: KeyDictionaryArgs(remotePath: _mfc.system, client: client),
            ),
            child: const Text('files'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('files'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(
      tester.widget<KeyDictsPage>(find.byType(KeyDictsPage)).open,
      _mfc.system,
    );
    expect(find.text('MIFARE Classic'), findsOneWidget, reason: 'its title');
    expect(find.text('No Flipper connected'), findsOneWidget);
  });
}
