// Classic for registration as the user drives it: a UID that will not do, or no
// Flipper, is said and starts nothing; Done ends the capture and the first
// test follows; one tap answers a test and the next one runs; a test that
// opened offers Save, which names the card once and never writes over another
// file; and a failure that trying again cannot fix offers no retry.
import 'dart:async';
import 'dart:math' show Random;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/check_line.dart';
import 'package:qunleashed/components/hex_input/hex_cells_view.dart';
import 'package:qunleashed/components/hex_input/hex_pad.dart';
import 'package:qunleashed/components/hex_slots.dart';
import 'package:qunleashed/components/icon.dart';
import 'package:qunleashed/components/info_panel.dart';
import 'package:qunleashed/components/key_cap.dart';
import 'package:qunleashed/components/screen_recording.dart';
import 'package:qunleashed/components/step_strip.dart';
import 'package:qunleashed/pages/tools/mifare/card_reader.dart';
import 'package:qunleashed/pages/tools/mifare/mfc_dump.dart';
import 'package:qunleashed/pages/tools/mifare/reader_key_wizard.dart';
import 'package:qunleashed/pages/tools/mifare/reader_key_wizard_page.dart';
import 'package:qunleashed/services/emulate/service.dart' show EmulateError;
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/native.dart';
import 'package:qunleashed/services/telemetry/scrub.dart';
import 'package:qunleashed/theme/theme.dart';

import 'fake_app_client.dart' show FakeAppClient;
import 'fake_system_clipboard.dart';
import 'reader_key_wizard_test.dart'
    show FakeDevice, authLine, readerRound, threeKeys;
import 'recover_reader_keys_test.dart'
    show FakeReaderCrack, FakeReaderKeys, keyHex, line, liveFailed;
import 'hex_input_helpers.dart';
import 'kept_lines.dart';
import 'view_size.dart';

const _cuid = 0x11111111;

/// The die at the UID's end.
final _die = find.byTooltip(l10n.rkwUidRandom);

/// A [Random] that rolls [bytes] in turn, round and round, and keeps what
/// each roll was asked to stay under.
class _Rolls implements Random {
  _Rolls(this.bytes);

  final List<int> bytes;
  final bounds = <int>[];
  var _rolled = 0;

  @override
  int nextInt(int max) {
    bounds.add(max);
    // Under the bound, as a real Random's are.
    return RangeError.checkValueInInterval(
      bytes[_rolled++ % bytes.length],
      0,
      max - 1,
    );
  }

  @override
  bool nextBool() => throw UnimplementedError();

  @override
  double nextDouble() => throw UnimplementedError();
}

/// Sector 0 key A ending with [ok] and [failed], the reader making [lines].
void Function(Map<String, String>) _reader(
  List<String> lines, {
  int ok = 0,
  int failed = 0,
}) => readerRound(lines, [authLine(0, 'A', ok: ok, failed: failed)]);

/// A saved dump's text, as far as the card it holds.
String _dumpText({
  required String uid,
  String atqa = '00 04',
  String sak = '08',
  String type = '1K',
}) => [
  'Filetype: Flipper NFC device',
  'Version: 4',
  'Device type: Mifare Classic',
  'UID: $uid',
  'ATQA: $atqa',
  'SAK: $sak',
  'Mifare Classic type: $type',
].join('\n');

/// A read of a card that ends when the test says.
class _FakeCardReader implements CardReader {
  final answer = Completer<HeldCard?>();
  var cancelled = false;

  @override
  Future<HeldCard?> read() => answer.future;

  @override
  void cancel() {
    cancelled = true;
    if (!answer.isCompleted) answer.complete(null);
  }
}

class _Harness {
  _Harness({
    FakeReaderCrack? recoverer,
    this.pickDump,
    this.overHome = false,
    this.random,
  }) : recoverer = recoverer ?? FakeReaderCrack();

  /// What the die rolls with; the page's own [Random] if null.
  final Random? random;

  /// The page pushed over a home page, as the app opens it.
  final bool overHome;

  final DumpPicker? pickDump;

  /// Every read the page started, in order.
  final readers = <_FakeCardReader>[];

  final device = FakeDevice();
  final FakeReaderCrack recoverer;
  final client = FakeAppClient();
  final built = <List<int>>[];

  Widget page() => MaterialApp(
    theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
    // '/wizard' opens over '/'.
    initialRoute: overHome ? '/wizard' : '/',
    routes: {if (overHome) '/': (_) => const Text('home')},
    onGenerateRoute: (_) => MaterialPageRoute<void>(builder: (_) => wizard()),
  );

  Widget wizard() => ReaderKeyWizardPage(
    client: client,
    pickDump: pickDump,
    random: random,
    readerFor: () {
      final reader = _FakeCardReader();
      readers.add(reader);
      return reader;
    },
    wizardFor: (identity) {
      built.add(identity.uid);
      return ReaderKeyWizard(
        device: device,
        identity: identity,
        recoverer: recoverer,
        filterOver: FakeReaderKeys.new,
      );
    },
  );
}

/// [text] on the card screen, not in the controls beside it.
Finder _onScreen(String text) =>
    find.descendant(of: find.byType(InfoPanel), matching: find.text(text));

/// How full the capture's bar is: null while there is no telling.
double? _bar(WidgetTester tester) => tester
    .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
    .value;

/// The sector keys ticked on the screen, their key found.
final _ticks = find.descendant(
  of: find.byType(InfoPanel),
  matching: find.byIcon(Icons.check),
);

/// The open pip of a sector key's next try, drawn while the reader may still
/// try it.
final _nextTry = find.descendant(
  of: find.byType(InfoPanel),
  matching: find.byWidgetPredicate(
    (w) =>
        w is Container &&
        w.constraints == const BoxConstraints.tightFor(width: 6, height: 16) &&
        (w.decoration as BoxDecoration?)?.border != null,
  ),
);

/// The UID the card screen shows, as far as it goes.
Finder _uidOnScreen(String hex) => find.descendant(
  of: find.byType(InfoPanel),
  matching: find.bySemanticsLabel(hex),
);

/// A UID typed on the pad of Android and iOS and in a desktop's field.
final _everyInput = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
  TargetPlatform.windows,
});

const _uidCell = hexCell;

/// Types [uid] as the platform does: into the field on a desktop; on a phone,
/// on the hex pad from the first cell, which a tap brings the pad up on.
Future<void> _typeUid(WidgetTester tester, String uid) async {
  final field = find.byType(TextField);
  if (field.evaluate().isNotEmpty) {
    await tester.enterText(field, uid);
    return;
  }
  await tester.ensureVisible(_uidCell(0));
  await tester.tap(_uidCell(0));
  await tester.pumpAndSettle();
  await typeOnHexPad(tester, uid);
}

const _clipboard = fakeClipboard;

/// The test step's label in the steps.
String _testStep(WidgetTester tester) =>
    tester.widget<StepStrip>(find.byType(StepStrip)).labels[2];

/// What the reader made of each key under test, by the lights' words.
List<String> _verdictWords(WidgetTester tester) => [
  for (final light in tester.widgetList<StatusLight>(
    find.descendant(
      of: find.byType(InfoPanel),
      matching: find.byType(StatusLight),
    ),
  ))
    light.text,
];

/// What Start does now: null while it is off.
VoidCallback? _start(WidgetTester tester) => tester
    .widget<FilledButton>(find.widgetWithText(FilledButton, l10n.rkwStart))
    .onPressed;

/// The fake Flipper answers in microtasks and zero timers; the spinner of a
/// busy round never settles, so this pumps rather than settling.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
  }
}

Future<_Harness> _started(
  WidgetTester tester, {
  FakeReaderCrack? recoverer,
  void Function(FakeDevice device)? setUp,
  bool overHome = false,
}) async {
  final h = _Harness(recoverer: recoverer, overHome: overHome);
  addTearDown(h.client.close);
  setUp?.call(h.device);
  await tester.pumpWidget(h.page());
  await _typeUid(tester, '11 11 11 11');
  await tester.pump();
  await tester.tap(find.text(l10n.rkwStart));
  await _settle(tester);
  return h;
}

/// The first test, after a capture of a reader trying keys 1, 2 and 3.
Future<_Harness> _testing(WidgetTester tester, {bool overHome = false}) async {
  final h = await _started(
    tester,
    setUp: (d) => d.onStop = _reader(threeKeys(), failed: 6),
    overHome: overHome,
  );
  await tester.tap(find.text(l10n.rkwDone));
  await _settle(tester);
  await tester.tap(find.text(l10n.rkwStartTesting));
  await _settle(tester);
  h.device.onStop = _reader(const [], ok: 1);
  return h;
}

/// A test the user said opened.
Future<_Harness> _opened(WidgetTester tester, {bool overHome = false}) async {
  final h = await _testing(tester, overHome: overHome);
  await tester.tap(find.text(l10n.rkwItOpened));
  await _settle(tester);
  return h;
}

final _nameField = find.byType(TextField);

/// [finder]'s widget inside one a screen reader hears as it changes.
Finder _heardAsItComes(Finder finder) => find.ancestor(
  of: finder,
  matching: find.byWidgetPredicate(
    (w) => w is Semantics && (w.properties.liveRegion ?? false),
  ),
);

/// What Keep testing does now: null while it is off.
VoidCallback? _keepTesting(WidgetTester tester) => tester
    .widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, l10n.rkwKeepTesting),
    )
    .onPressed;

/// What the name field says is wrong; null when nothing is.
String? _nameError(WidgetTester tester) =>
    tester.widget<TextField>(_nameField).decoration?.errorText;

/// What the [label] button - Save card or Rename - does; null while it is off.
VoidCallback? _press(WidgetTester tester, String label) => tester
    .widget<FilledButton>(find.widgetWithText(FilledButton, label))
    .onPressed;

/// Types [name] and presses [button], Save card unless given.
Future<void> _saveAs(WidgetTester tester, String name, {String? button}) async {
  await tester.enterText(_nameField, name);
  await tester.pump();
  await tester.tap(find.text(button ?? l10n.rkwSave));
  await _settle(tester);
}

void main() {
  installFakeSystemClipboard();

  test('a UID is as many bytes of hex as asked, spaced or not', () {
    expect(parseUid('11 22 33 4f', length: 4), [0x11, 0x22, 0x33, 0x4F]);
    expect(parseUid('04:A1:B2:F3:C4:D5:E6', length: 7), [
      4,
      0xA1,
      0xB2,
      0xF3,
      0xC4,
      0xD5,
      0xE6,
    ]);
    expect(parseUid('04:A1:B2:F3:C4:D5:E6', length: 4), isNull);
    expect(parseUid('11223344', length: 7), isNull);
    expect(parseUid('112233', length: 4), isNull);
    expect(parseUid('1122334G', length: 4), isNull);
    expect(parseUid('88 22 33 44', length: 4), isNull, reason: 'cascade tag');
    expect(parseUid('04 A1 B2 88 C4 D5 E6', length: 7), isNull);
    expect(parseUid('04 88 B2 F3 C4 D5 E6', length: 7), hasLength(7));
  });

  test(
    "a random 7-byte UID is rolled as the firmware's generator rolls one",
    () {
      // 0x88 every roll: the cascade tag wherever a cascade could start.
      final seven = _Rolls(const [0x88]);
      final uid = MfcIdentity.randomUid(7, seven);
      expect(uid, [0x04, 0x88, 0x88, 0x89, 0x88, 0x88, 0x88]);
      expect(MfcIdentity.hasCascadeTag(uid), isFalse);
      expect(seven.bounds, everyElement(0x100));
      // Set, not toggled: an odd byte stays as it was rolled.
      for (final byte in const [0x89, 0xFF]) {
        expect(
          MfcIdentity.randomUid(7, _Rolls([byte]))[3],
          byte,
          reason: '$byte',
        );
      }
      expect(() => MfcIdentity.randomUid(5, Random()), throwsArgumentError);
    },
  );

  test('a random 4-byte UID starts with any byte but 08, 88 and F8, each as '
      'likely', () {
    // Every roll the first byte can have, each to a byte of its own.
    final firsts = <int>{};
    for (var roll = 0; roll < 0x100 - 3; roll++) {
      // After the first, any byte will do, and an even fourth stays even.
      final rolls = _Rolls([roll, 0x08, 0x88, 0xF8]);
      final uid = MfcIdentity.randomUid(4, rolls);
      expect(rolls.bounds, [0x100 - 3, 0x100, 0x100, 0x100]);
      expect(uid.sublist(1), [0x08, 0x88, 0xF8], reason: 'rolled as they are');
      firsts.add(uid.first);
    }
    expect(firsts, {
      for (var byte = 0; byte < 0x100; byte++)
        if (byte != 0x08 && byte != 0x88 && byte != 0xF8) byte,
    });
  });

  for (final bytes in const [4, 7]) {
    testWidgets(
      'the die puts in a random $bytes-byte UID, another over it, and Start '
      'takes the last',
      (tester) async {
        // Two UIDs' worth of rolls, of either length.
        final h = _Harness(
          random: _Rolls([for (var i = 1; i <= 12; i++) i * 0x11]),
        );
        addTearDown(h.client.close);
        await tester.pumpWidget(h.page());
        await tester.tap(find.text(l10n.rkwUidBytes(bytes)));
        await tester.pump();

        await tester.ensureVisible(_die);
        await tester.tap(_die);
        await tester.pump();
        expect(find.text(l10n.rkwUidReady(bytes * 2)), findsOneWidget);
        await tester.tap(_die);
        await tester.pump();
        if (defaultTargetPlatform == TargetPlatform.windows) {
          expect(
            tester
                .widget<TextField>(find.byType(TextField))
                .controller!
                .selection,
            TextSelection.collapsed(offset: bytes * 2),
            reason: 'the caret after the UID, as typing it leaves it',
          );
        }
        await tester.tap(find.text(l10n.rkwStart));
        await _settle(tester);

        expect(h.built.single, switch (bytes) {
          4 => [0x56, 0x66, 0x77, 0x88],
          _ => [0x04, 0x77, 0x88, 0x99, 0xAA, 0xBB, 0xCC],
        }, reason: 'the second roll');
      },
      variant: _everyInput,
    );
  }

  // The touches are in the recording too, and the pad's keys do not move.
  testWidgets('a UID is typed on the phone\'s keyboard while the screen is '
      'recorded', (tester) async {
    final harness = _Harness();
    await tester.pumpWidget(ScreenRecording(on: true, child: harness.page()));

    expect(find.byType(HexCellsView), findsNothing);
    await tester.enterText(find.byType(TextField), '04A1B2C3');
    await tester.pump();

    expect(find.text(l10n.rkwUidReady(8)), findsOneWidget);
    expect(find.byType(HexPad), findsNothing);
  }, variant: TargetPlatformVariant.mobile());

  testWidgets('the UID counts its digits, and Start waits for all of them', (
    tester,
  ) async {
    final h = _Harness();
    addTearDown(h.client.close);
    await tester.pumpWidget(h.page());
    expect(find.text(l10n.rkwUidDigits(0, 8)), findsOneWidget);
    expect(find.text(l10n.rkwStartNeedUid(8)), findsOneWidget);
    expect(_onScreen(l10n.rkwScreenWaitUid(8)), findsOneWidget);

    await _typeUid(tester, '04 A1');
    await tester.pump();
    expect(find.text(l10n.rkwUidDigits(4, 8)), findsOneWidget);
    expect(_uidOnScreen('04 A1'), findsOneWidget, reason: 'as it is typed');
    expect(_start(tester), isNull);

    await _typeUid(tester, '04 A1 B2 C3');
    await tester.pump();
    expect(find.text(l10n.rkwUidReady(8)), findsOneWidget);
    expect(find.text(l10n.rkwStartReady), findsOneWidget);
    expect(_uidOnScreen('04 A1 B2 C3'), findsOneWidget);
    expect(_start(tester), isNotNull);
  }, variant: _everyInput);

  testWidgets('a UID that will not do is said, and starts nothing', (
    tester,
  ) async {
    final h = _Harness();
    addTearDown(h.client.close);
    await tester.pumpWidget(h.page());

    for (final (uid, said) in [
      ('04 A1 B2 F3 C4 D5 E6', l10n.rkwUidInvalid(4)),
      ('04 A1 B2 GG', l10n.rkwUidInvalid(4)),
      ('88 11 22 33', l10n.rkwUidCascade),
    ]) {
      await tester.enterText(find.byType(TextField), uid);
      await tester.pump();
      expect(find.text(said), findsOneWidget, reason: uid);
      expect(_start(tester), isNull, reason: uid);
    }

    await tester.enterText(find.byType(TextField), '04 A1 B2 F3 C4 D5 E6');
    await tester.tap(find.text(l10n.rkwUidBytes(7)));
    await tester.pump();
    expect(find.text(l10n.rkwUidInvalid(7)), findsNothing);
    expect(find.text(l10n.rkwUidReady(14)), findsOneWidget);
    expect(h.built, isEmpty);
    // A pad has no G, and no cell past the last: on a phone only a cascade
    // tag is left to refuse, and the phone's own tests do.
  }, variant: TargetPlatformVariant.desktop());

  testWidgets('7 bytes takes a 7-byte UID', (tester) async {
    final h = _Harness();
    addTearDown(h.client.close);
    await tester.pumpWidget(h.page());

    await tester.tap(find.text(l10n.rkwUidBytes(7)));
    await tester.pump();
    expect(find.text(l10n.rkwUidDigits(0, 14)), findsOneWidget);
    await _typeUid(tester, '04 A1 B2 F3 C4 D5 E6');
    await tester.pump();
    await tester.tap(find.text(l10n.rkwStart));
    await _settle(tester);

    expect(h.built.single, [0x04, 0xA1, 0xB2, 0xF3, 0xC4, 0xD5, 0xE6]);
    expect(
      MfcDump.parse(h.device.files[h.device.emulating]!).type,
      MfcType.classic1k,
    );
  }, variant: _everyInput);

  testWidgets('with no dump to pick from, the UID is typed', (tester) async {
    final h = _Harness();
    addTearDown(h.client.close);
    await tester.pumpWidget(h.page());

    expect(find.text(l10n.rkwSourceDump), findsNothing);
    expect(find.text(l10n.rkwUidLabel), findsOneWidget);
  });

  testWidgets("a saved dump is chosen, and the capture answers as its card", (
    tester,
  ) async {
    final answers = <({String name, String text})?>[
      null,
      (
        name: 'Office card',
        text: _dumpText(
          uid: '04 A1 B2 C3 D4 E5 F6',
          atqa: '00 42',
          sak: '18',
          type: '4K',
        ),
      ),
    ];
    final h = _Harness(pickDump: (_) async => answers.removeAt(0));
    addTearDown(h.client.close);
    await tester.pumpWidget(h.page());

    await tester.tap(find.text(l10n.rkwSourceDump));
    await tester.pump();
    expect(find.byType(TextField), findsNothing, reason: 'no UID to type');
    expect(_start(tester), isNull);
    expect(find.text(l10n.rkwDumpNone), findsOneWidget);

    await tester.tap(find.text(l10n.rkwDumpChoose));
    await _settle(tester);
    expect(find.text('Office card'), findsNothing, reason: 'none picked');
    expect(find.text(l10n.rkwDumpNone), findsOneWidget);

    await tester.tap(find.text(l10n.rkwDumpChoose));
    await _settle(tester);
    expect(find.text('Office card'), findsOneWidget);
    expect(_uidOnScreen('04 A1 B2 C3 D4 E5 F6'), findsOneWidget);
    for (final fact in [
      '00 42',
      '18',
      l10n.rkwScreenBlankOf(l10n.rkwCardType('4K')),
      l10n.rkwScreenFromDump('Office card'),
    ]) {
      expect(_onScreen(fact), findsOneWidget, reason: fact);
    }
    expect(find.text(l10n.rkwDumpNone), findsNothing);
    expect(find.text(l10n.rkwDumpChange), findsOneWidget);

    await tester.tap(find.text(l10n.rkwStart));
    await _settle(tester);

    expect(h.built.single, [0x04, 0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0xF6]);
    final emulated = MfcDump.parse(h.device.files[h.device.emulating]!);
    expect(emulated.atqa, [0x00, 0x42]);
    expect(emulated.sak, 0x18);
    expect(emulated.type, MfcType.classic4k);
  });

  testWidgets('back to a typed UID, the dump is not used', (tester) async {
    final h = _Harness(
      pickDump: (_) async =>
          (name: 'Office card', text: _dumpText(uid: '22 22 22 22')),
    );
    addTearDown(h.client.close);
    await tester.pumpWidget(h.page());

    await tester.tap(find.text(l10n.rkwSourceDump));
    await tester.pump();
    await tester.tap(find.text(l10n.rkwDumpChoose));
    await _settle(tester);
    await tester.tap(find.text(l10n.rkwSourceTyped));
    await tester.pump();
    await _typeUid(tester, '11 11 11 11');
    await tester.pump();
    await tester.tap(find.text(l10n.rkwStart));
    await _settle(tester);

    expect(h.built.single, [0x11, 0x11, 0x11, 0x11]);
  });

  testWidgets('a dump with no card in it says so, and keeps the last one', (
    tester,
  ) async {
    final answers = [
      (name: 'Office card', text: _dumpText(uid: '22 22 22 22')),
      (name: 'Broken gym', text: _dumpText(uid: '22 ?? 22 22')),
    ];
    recordKeptLines();
    final h = _Harness(pickDump: (_) async => answers.removeAt(0));
    addTearDown(h.client.close);
    await tester.pumpWidget(h.page());

    await tester.tap(find.text(l10n.rkwSourceDump));
    await tester.pump();
    await tester.tap(find.text(l10n.rkwDumpChoose));
    await _settle(tester);
    await tester.tap(find.text(l10n.rkwDumpChange));
    await _settle(tester);

    expect(find.text(l10n.rkwDumpUnreadable('Broken gym')), findsOneWidget);
    expect(find.text('Office card'), findsOneWidget);
    // Named the way the scrubber can find the whole of it.
    final line = keptAbout('[ReaderKeyWizard]').single;
    expect(line, contains('Broken gym'));
    expect(Scrub.outbound(line), isNot(contains('Broken')));
    await tester.tap(find.text(l10n.rkwStart));
    await _settle(tester);
    expect(h.built.single, [0x22, 0x22, 0x22, 0x22]);
  });

  testWidgets('beside Start, what each source still needs', (tester) async {
    final h = _Harness(pickDump: (_) async => null);
    addTearDown(h.client.close);
    await tester.pumpWidget(h.page());

    for (final (source, needs, screen, slots) in [
      (l10n.rkwSourceDump, l10n.rkwDumpNone, l10n.rkwScreenWaitDump, false),
      (l10n.rkwSourceRead, l10n.rkwReadNone, l10n.rkwScreenWaitCard, false),
      (
        l10n.rkwSourceTyped,
        l10n.rkwStartNeedUid(8),
        l10n.rkwScreenWaitUid(8),
        true,
      ),
    ]) {
      await tester.tap(find.text(source));
      await tester.pump();
      expect(find.text(needs), findsOneWidget, reason: source);
      expect(_onScreen(screen), findsOneWidget, reason: source);
      expect(
        find.descendant(
          of: find.byType(InfoPanel),
          matching: find.byType(HexSlots),
        ),
        slots ? findsOneWidget : findsNothing,
        reason: '$source: slots to type into',
      );
      expect(_start(tester), isNull, reason: source);
    }
  });

  group('on a phone, the UID', () {
    testWidgets('is typed on a hex pad that comes up from a cell, and goes '
        'once the last digit is in', (tester) async {
      final semantics = tester.ensureSemantics();
      final h = _Harness();
      addTearDown(h.client.close);
      await tester.pumpWidget(h.page());

      expect(find.byType(TextField), findsNothing, reason: 'no keyboard');
      expect(find.byType(HexPad), findsNothing, reason: 'not yet asked for');
      await _typeUid(tester, '04 A1 B2');
      expect(find.byType(HexPad), findsOneWidget);
      expect(find.text(l10n.rkwUidDigits(6, 8)), findsOneWidget);
      expect(tester.getSemantics(find.byType(HexCellsView)).value, '04A1B2··');
      expect(_uidOnScreen('04 A1 B2'), findsOneWidget);

      await tester.tap(hexPadKey(0xC));
      await tester.tap(hexPadKey(3));
      await tester.pump();
      expect(find.byType(HexPad), findsNothing, reason: 'Start in view');
      expect(find.text(l10n.rkwUidReady(8)), findsOneWidget);
      expect(_start(tester), isNotNull);

      await tester.tap(_uidCell(5));
      await tester.pump();
      expect(find.byType(HexPad), findsOneWidget, reason: 'back for a fix');
      await tester.tap(hexPadKey(0xD));
      await tester.pump();
      expect(find.byType(HexPad), findsOneWidget, reason: 'full, not filled');
      expect(_uidOnScreen('04 A1 BD C3'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets("comes up from a screen reader's double tap on the cells", (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final h = _Harness();
      addTearDown(h.client.close);
      await tester.pumpWidget(h.page());

      final cells = tester.getSemantics(find.byType(HexCellsView));
      cells.owner!.performAction(cells.id, SemanticsAction.tap);
      await tester.pumpAndSettle();
      expect(find.byType(HexPad), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('pad goes on Back first and on a tap on the page, not on one '
        'on a control', (tester) async {
      final h = _Harness(overHome: true);
      addTearDown(h.client.close);
      await tester.pumpWidget(h.page());
      await _typeUid(tester, '04');

      await tester.tap(find.text(l10n.rkwUidBytes(7)));
      await tester.pump();
      expect(find.byType(HexPad), findsOneWidget, reason: 'a control');
      expect(find.text(l10n.rkwUidDigits(2, 14)), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(HexPad), findsNothing);
      expect(find.text(l10n.rkwCardHeading), findsOneWidget, reason: 'stays');

      await tester.tap(_uidCell(2));
      await tester.pumpAndSettle();
      expect(find.byType(HexPad), findsOneWidget);
      // Scrolled back to it: the page kept the cells above the pad.
      await tester.ensureVisible(find.text(l10n.rkwCardHeading));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.rkwCardHeading));
      await tester.pump();
      expect(find.byType(HexPad), findsNothing);

      await tester.tap(_uidCell(2));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(l10n.rkwSourceRead));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.rkwSourceRead));
      await tester.pump();
      expect(find.byType(HexPad), findsNothing, reason: 'another source');
      await tester.tap(find.text(l10n.rkwSourceTyped));
      await tester.pump();
      expect(find.byType(HexPad), findsNothing, reason: 'until a cell asks');

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('home'), findsOneWidget, reason: 'then Back leaves');
    });

    testWidgets("the app bar's arrow leaves with the pad up", (tester) async {
      final h = _Harness(overHome: true);
      addTearDown(h.client.close);
      await tester.pumpWidget(h.page());
      await _typeUid(tester, '04');

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('home'), findsOneWidget);
    });

    testWidgets('keeps the cells in view above the pad, held sideways', (
      tester,
    ) async {
      sizeView(tester, const Size(740, 360));
      final h = _Harness();
      addTearDown(h.client.close);
      await tester.pumpWidget(h.page());
      await tester.tap(find.text(l10n.rkwUidBytes(7)));
      await tester.pump();
      await _typeUid(tester, '04');
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final pad = tester.getRect(find.byType(HexPad));
      expect(
        tester.getRect(_uidCell(13)).bottom,
        lessThanOrEqualTo(pad.top),
        reason: "the second row's last cell",
      );
    });

    testWidgets('rolled with the pad up, puts the pad away as its last digit '
        'would', (tester) async {
      final h = _Harness(random: _Rolls(const [0x11, 0x22, 0x33, 0x44, 0x55]));
      addTearDown(h.client.close);
      await tester.pumpWidget(h.page());
      await _typeUid(tester, '11');

      await tester.ensureVisible(_die);
      await tester.tap(_die);
      await tester.pump();
      expect(find.byType(HexPad), findsNothing, reason: 'Start in view');
      expect(_uidOnScreen('12 22 33 44'), findsOneWidget);

      await tester.tap(_uidCell(3));
      await tester.pump();
      await tester.ensureVisible(_die);
      await tester.tap(_die);
      await tester.pump();
      expect(
        find.byType(HexPad),
        findsOneWidget,
        reason: 'already full: the roll is no last digit',
      );
      expect(_uidOnScreen('56 11 22 33'), findsOneWidget, reason: 'rolled');
    });

    testWidgets('Enter on the die rolls, and again, rather than starting '
        'with the UID it replaces', (tester) async {
      final h = _Harness(
        random: _Rolls(const [0x22, 0x33, 0x44, 0x55, 0x66, 0x77]),
      );
      addTearDown(h.client.close);
      await tester.pumpWidget(h.page());
      await _typeUid(tester, '11 11 11 11');

      // A hardware keyboard: Tab from the cells is the die.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final die = tester.element(
        find.descendant(of: _die, matching: find.byType(QIcon)),
      );
      expect(Focus.of(die).hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      expect(_uidOnScreen('23 33 44 55'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);

      expect(h.built, isEmpty);
      expect(_uidOnScreen('67 77 22 33'), findsOneWidget);
    });

    testWidgets('keeps its digits when its length changes', (tester) async {
      final h = _Harness();
      addTearDown(h.client.close);
      await tester.pumpWidget(h.page());
      await _typeUid(tester, '04 A1 B2 C3');

      await tester.tap(find.text(l10n.rkwUidBytes(7)));
      await tester.pump();
      expect(find.text(l10n.rkwUidDigits(8, 14)), findsOneWidget);
      expect(_start(tester), isNull);

      await tester.tap(find.text(l10n.rkwUidBytes(4)));
      await tester.pump();
      expect(find.text(l10n.rkwUidReady(8)), findsOneWidget);
      expect(_start(tester), isNotNull);
    });

    testWidgets('that is a cascade tag is said once every digit is in', (
      tester,
    ) async {
      final h = _Harness();
      addTearDown(h.client.close);
      await tester.pumpWidget(h.page());

      await _typeUid(tester, '88 11 22');
      expect(find.text(l10n.rkwUidCascade), findsNothing, reason: 'typing');
      await _typeUid(tester, '88 11 22 33');
      expect(find.text(l10n.rkwUidCascade), findsOneWidget);
      expect(_start(tester), isNull);

      await tester.ensureVisible(find.text(l10n.rkwUidBytes(7)));
      await tester.tap(find.text(l10n.rkwUidBytes(7)));
      await tester.pump();
      for (final (uid, cascade) in [
        ('04 A1 B2 88 C4 D5 E6', true),
        ('04 88 B2 F3 C4 D5 E6', false),
      ]) {
        await _typeUid(tester, uid);
        expect(
          find.text(l10n.rkwUidCascade),
          cascade ? findsOneWidget : findsNothing,
          reason: uid,
        );
        expect(_start(tester), cascade ? isNull : isNotNull, reason: uid);
      }
    });

    testWidgets('is pasted whole, written any usual way, or the paste says '
        'why not', (tester) async {
      final h = _Harness();
      addTearDown(h.client.close);
      await tester.pumpWidget(h.page());
      await _typeUid(tester, '11');

      _clipboard('04 A1 B2 C3 D4 E5 F6');
      await tester.tap(find.byTooltip(l10n.keyDictsPaste));
      await tester.pump();
      expect(find.text(l10n.rkwUidClipboardNoUid(4)), findsOneWidget);
      expect(find.text(l10n.rkwUidDigits(2, 8)), findsNothing, reason: 'said');

      _clipboard('04', fails: true);
      await tester.tap(find.byTooltip(l10n.keyDictsPaste));
      await tester.pump();
      expect(find.text(l10n.keyDictsClipboardUnreadable), findsOneWidget);
      expect(find.text(l10n.rkwUidClipboardNoUid(4)), findsNothing);

      _clipboard('04:a1:b2:c3');
      await tester.tap(find.byTooltip(l10n.keyDictsPaste));
      await tester.pump();
      expect(find.text(l10n.rkwUidReady(8)), findsOneWidget);
      expect(_uidOnScreen('04 A1 B2 C3'), findsOneWidget);
    });

    testWidgets('Enter on a hardware keyboard and a tap in one frame build '
        'one wizard', (tester) async {
      final h = _Harness();
      addTearDown(h.client.close);
      await tester.pumpWidget(h.page());
      await _typeUid(tester, '11 11 11 11');

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.tap(find.text(l10n.rkwStart), warnIfMissed: false);
      await _settle(tester);

      expect(h.built, hasLength(1));
    });

    testWidgets('Enter in the frame of the last digit, typed on a hardware '
        'keyboard, starts with it', (tester) async {
      final h = _Harness();
      addTearDown(h.client.close);
      await tester.pumpWidget(h.page());
      await _typeUid(tester, '11 11 11 1');

      await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);

      expect(h.built.single, [0x11, 0x11, 0x11, 0x11]);
    });
  });

  group('a card read off the Flipper', () {
    Future<_Harness> reading(WidgetTester tester) async {
      final h = _Harness();
      addTearDown(h.client.close);
      await tester.pumpWidget(h.page());
      await tester.tap(find.text(l10n.rkwSourceRead));
      await tester.pump();
      await tester.tap(find.text(l10n.rkwReadCard));
      await tester.pump();
      return h;
    }

    VoidCallback? start(WidgetTester tester) => tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, l10n.rkwStart))
        .onPressed;

    testWidgets('is the one the capture answers as', (tester) async {
      final h = await reading(tester);
      expect(find.text(l10n.rkwReading), findsOneWidget);
      expect(start(tester), isNull, reason: 'the NFC app is busy reading');

      h.readers.single.answer.complete((
        uid: const [0x04, 0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0xF6],
        atqa: const [0x00, 0x44],
        sak: 0x18,
      ));
      await tester.pump();
      expect(find.text(l10n.rkwReading), findsNothing);
      expect(
        find.text(l10n.rkwReadDone(l10n.rkwCardType('4K'))),
        findsOneWidget,
      );
      expect(_uidOnScreen('04 A1 B2 C3 D4 E5 F6'), findsOneWidget);
      for (final fact in [
        '00 44',
        '18',
        l10n.rkwScreenBlankOf(l10n.rkwCardType('4K')),
        l10n.rkwScreenFromRead,
      ]) {
        expect(_onScreen(fact), findsOneWidget, reason: fact);
      }

      await tester.tap(find.text(l10n.rkwStart));
      await _settle(tester);

      expect(h.built.single, [0x04, 0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0xF6]);
      final emulated = MfcDump.parse(h.device.files[h.device.emulating]!);
      expect(emulated.atqa, [0x00, 0x44]);
      expect(emulated.sak, 0x18);
      expect(emulated.type, MfcType.classic4k);
    });

    testWidgets('cancelled, is none, and Start says to read one', (
      tester,
    ) async {
      final h = await reading(tester);

      await tester.tap(find.text(l10n.commonCancel));
      await tester.pump();
      expect(h.readers.single.cancelled, isTrue);
      expect(find.text(l10n.rkwReadCard), findsOneWidget);

      await tester.tap(find.text(l10n.rkwStart));
      await _settle(tester);
      expect(find.text(l10n.rkwReadNone), findsOneWidget);
      expect(h.built, isEmpty);
    });

    testWidgets('of another kind is said, and starts nothing', (tester) async {
      final h = await reading(tester);
      h.readers.single.answer.complete((
        uid: const [0x04, 0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0xF6],
        atqa: const [0x03, 0x44],
        sak: 0x20,
      ));
      await tester.pump();
      expect(find.text(l10n.rkwReadNotClassic('20')), findsOneWidget);
      expect(start(tester), isNull);
      expect(h.built, isEmpty);
    });

    testWidgets('that failed says why, and keeps the card read before', (
      tester,
    ) async {
      final h = await reading(tester);
      h.readers.single.answer.complete((
        uid: const [0x22, 0x22, 0x22, 0x22],
        atqa: const [0x00, 0x04],
        sak: 0x08,
      ));
      await tester.pump();

      for (final (error, said) in [
        (CardReadError.firmware, l10n.rkwReadFirmware),
        (CardReadError.busy, l10n.rkwErrorBusy),
        (CardReadError.failed, l10n.rkwReadFailed),
        (CardReadError.notConnected, l10n.mfErrorNotConnected),
      ]) {
        await tester.tap(find.text(l10n.rkwReadAgain));
        await tester.pump();
        expect(start(tester), isNull, reason: 'reading again');
        h.readers.last.answer.completeError(CardReadException(error));
        await tester.pump();
        expect(find.text(said), findsOneWidget, reason: error.name);
      }

      await tester.tap(find.text(l10n.rkwStart));
      await _settle(tester);
      expect(h.built.single, [0x22, 0x22, 0x22, 0x22]);
    });

    testWidgets('ended by anything, can be read again', (tester) async {
      final h = await reading(tester);

      h.readers.single.answer.completeError(StateError('not a read error'));
      await tester.pump();

      expect(find.text(l10n.rkwReading), findsNothing);
      expect(
        tester
            .widget<OutlinedButton>(
              find.ancestor(
                of: find.text(l10n.rkwReadCard),
                matching: find.byWidgetPredicate((w) => w is OutlinedButton),
              ),
            )
            .onPressed,
        isNotNull,
      );
    });

    testWidgets('left waiting, ends with its source or its page', (
      tester,
    ) async {
      final h = await reading(tester);
      await tester.tap(find.text(l10n.rkwSourceTyped));
      await tester.pump();
      expect(h.readers.single.cancelled, isTrue);

      await tester.tap(find.text(l10n.rkwSourceRead));
      await tester.pump();
      await tester.tap(find.text(l10n.rkwReadCard));
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      expect(h.readers.last.cancelled, isTrue);
    });
  });

  group('the steps', () {
    StepStrip steps(WidgetTester tester) =>
        tester.widget<StepStrip>(find.byType(StepStrip));

    testWidgets('start at the card', (tester) async {
      final h = _Harness();
      addTearDown(h.client.close);
      await tester.pumpWidget(h.page());

      expect(steps(tester).current, 0);
      expect(steps(tester).labels.first, l10n.rkwStepCard);
    });

    testWidgets('behind the card, say which', (tester) async {
      await _started(tester);

      expect(steps(tester).current, 1);
      expect(steps(tester).labels.take(2), [
        l10n.rkwStepCardDone('11111111'),
        l10n.rkwStepCapture,
      ]);
    });

    testWidgets('behind the capture, say how many keys it found', (
      tester,
    ) async {
      await _testing(tester);

      expect(steps(tester).current, 2);
      expect(steps(tester).labels[1], l10n.rkwStepCaptureDone(3));
    });

    testWidgets('a capture with nothing in it is still at Capture', (
      tester,
    ) async {
      await _started(
        tester,
        setUp: (d) => d.onStop = readerRound(const [], const []),
      );
      await tester.tap(find.text(l10n.rkwDone));
      await _settle(tester);

      expect(find.text(l10n.rkwNoReader), findsOneWidget);
      expect(steps(tester).current, 1);
    });

    testWidgets('a test that fails is still at Test', (tester) async {
      final h = await _testing(tester);
      h.device.onStop = null;
      await tester.tap(find.text(l10n.rkwNotOpened));
      await _settle(tester);

      expect(find.text(l10n.rkwErrorNoLog), findsOneWidget);
      expect(steps(tester).current, 2);
    });
  });

  for (final (name, size, platform) in [
    ('a phone', const Size(360, 740), TargetPlatform.android),
    ('a desktop', const Size(1280, 800), TargetPlatform.windows),
  ]) {
    testWidgets('fits $name, whatever the source', (tester) async {
      sizeView(tester, size);
      final h = _Harness(
        pickDump: (_) async => (
          name: 'A dump with a rather long name, as people give them',
          text: _dumpText(uid: '04 A1 B2 C3 D4 E5 F6', type: '4K'),
        ),
      );
      addTearDown(h.client.close);
      await tester.pumpWidget(h.page());

      await tester.tap(find.text(l10n.rkwUidBytes(7)));
      await tester.pump();
      await _typeUid(tester, '04 A1 B2 C3 D4 E5 F6');
      await tester.pump();
      // On a phone the page scrolled to keep the cells above the pad.
      await tester.ensureVisible(find.text(l10n.rkwSourceDump));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.rkwSourceDump));
      await tester.pump();
      await tester.tap(find.text(l10n.rkwDumpChoose));
      await _settle(tester);
      await tester.tap(find.text(l10n.rkwSourceRead));
      await tester.pump();
      await tester.tap(find.text(l10n.rkwReadCard));
      await tester.pump();

      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(platform));
  }

  testWidgets('Enter and a tap in one frame build one wizard', (tester) async {
    final h = _Harness();
    addTearDown(h.client.close);
    await tester.pumpWidget(h.page());

    await tester.enterText(find.byType(TextField), '11 11 11 11');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.tap(find.text(l10n.rkwStart), warnIfMissed: false);
    await _settle(tester);

    expect(h.built, hasLength(1));
  }, variant: TargetPlatformVariant.desktop());

  testWidgets('no Flipper is said, and starts nothing', (tester) async {
    final h = _Harness();
    addTearDown(h.client.close);
    h.client.connected = false;
    await tester.pumpWidget(h.page());

    await _typeUid(tester, '11 11 11 11');
    await tester.pump();
    await tester.tap(find.text(l10n.rkwStart));
    await _settle(tester);

    expect(find.text(l10n.mfErrorNotConnected), findsOneWidget);
    expect(h.built, isEmpty);
  });

  testWidgets('a capture leads to the tests, one tap each', (tester) async {
    final h = await _started(
      tester,
      setUp: (d) => d.onStop = _reader(threeKeys(), failed: 6),
    );
    expect(find.text(l10n.rkwHoldStill), findsOneWidget);
    expect(h.device.emulated(0), 'FFFFFFFFFFFF');

    await tester.tap(find.text(l10n.rkwDone));
    await _settle(tester);
    expect(find.text(l10n.rkwCapturedTitle(3)), findsOneWidget);
    expect(find.text(l10n.rkwCheckStopped), findsOneWidget);
    expect(h.device.starts, 1, reason: 'the tests wait for the user');
    await tester.tap(find.text(l10n.rkwStartTesting));
    await _settle(tester);
    expect(find.text(l10n.rkwTestTitle(1)), findsOneWidget);
    expect(_testStep(tester), l10n.rkwTestN(1));
    expect(_onScreen(l10n.rkwScreenTestKeys), findsOneWidget);
    expect(_onScreen(keyHex(3)), findsOneWidget);
    expect(_onScreen(l10n.rkwKeyOf(1, 3)), findsOneWidget);
    expect(_onScreen(l10n.rkwNextIfShut('0A ${keyHex(2)}')), findsOneWidget);
    expect(find.text(l10n.rkwScreenEmulating), findsOneWidget);
    expect(_verdictWords(tester), [
      l10n.rkwScreenEmulating,
    ], reason: 'old firmware: no word on the keys');
    expect(find.text(l10n.rkwHistoryTitle), findsNothing);
    expect(h.device.emulated(0), keyHex(3));

    h.device.onStop = _reader(const [], ok: 1);
    await tester.tap(find.text(l10n.rkwNotOpened));
    await _settle(tester);
    expect(find.text(l10n.rkwTestTitle(2)), findsOneWidget);
    expect(_onScreen(keyHex(2)), findsOneWidget);
    expect(_onScreen(l10n.rkwKeyOf(2, 3)), findsOneWidget);
    expect(find.text(l10n.rkwHistoryTitle), findsOneWidget);
    expect(find.text(l10n.rkwTestN(1)), findsOneWidget);
    expect(find.text(l10n.rkwHistoryShut), findsOneWidget);
    expect(find.text('0A ${keyHex(3)}'), findsOneWidget);
    expect(h.device.emulated(0), keyHex(2));

    await tester.tap(find.text(l10n.rkwItOpened));
    await _settle(tester);
    expect(find.text(l10n.rkwOpenedHeading(2)), findsOneWidget);
    expect(find.text(l10n.rkwOpenedHint), findsOneWidget);
    expect(_testStep(tester), l10n.rkwStepOpened(2));
    final steps = tester.widget<StepStrip>(find.byType(StepStrip));
    expect((steps.current, steps.currentDone), (3, false));
    expect(steps.labels[3], l10n.rkwStepSave);
    expect(find.text(l10n.rkwScreenStopped), findsOneWidget);
    expect(_onScreen(l10n.rkwNextNone), findsNothing, reason: 'none to come');
    expect(
      tester.getTopLeft(find.text(l10n.rkwHistoryOpened)).dy,
      lessThan(tester.getTopLeft(find.text(l10n.rkwHistoryShut)).dy),
      reason: 'the latest first',
    );
    expect(h.device.emulating, isNull);

    await tester.tap(find.text(l10n.rkwKeepTesting));
    await _settle(tester);
    expect(find.text(l10n.rkwTestTitle(3)), findsOneWidget);
  });

  testWidgets('the tests after one that opened, done, are back at it with '
      'Save', (tester) async {
    await _opened(tester);
    await tester.tap(find.text(l10n.rkwKeepTesting));
    await _settle(tester);
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text(l10n.rkwNotOpened));
      await _settle(tester);
    }

    expect(find.text(l10n.rkwOpenedHeading(1)), findsOneWidget);
    expect(find.text(l10n.rkwNoMoreTests), findsOneWidget);
    expect(find.text(l10n.rkwOpenedHint), findsNothing);
    expect(find.text(l10n.rkwSave), findsOneWidget);
    expect(find.text(l10n.rkwKeepTesting), findsNothing);
    expect(find.text(l10n.rkwCaptureAgain), findsOneWidget);
  });

  testWidgets("a finished test's key the reader never got to is a muted chip, "
      'unmarked', (tester) async {
    final h = await _started(
      tester,
      setUp: (d) => d.onStop = readerRound(
        [...threeKeys(), line(9, 9, sector: 14, uid: _cuid)],
        [authLine(0, 'A', failed: 6), authLine(14, 'A', failed: 2)],
      ),
    );
    await tester.tap(find.text(l10n.rkwDone));
    await _settle(tester);
    await tester.tap(find.text(l10n.rkwStartTesting));
    await _settle(tester);
    // Refused at 14A, the reader never went on to 0A.
    h.device.onStop = readerRound(const [], [authLine(14, 'A', failed: 1)]);
    await tester.tap(find.text(l10n.rkwNotOpened));
    await _settle(tester);

    final chip = find
        .ancestor(
          of: find.text('0A ${keyHex(3)}'),
          matching: find.byType(Container),
        )
        .first;
    final colors = tester.element(chip).appColors;
    final tint = (tester.widget<Container>(chip).decoration! as BoxDecoration)
        .color!
        .withValues(alpha: 1);
    expect(tint, colors.textMuted);
    expect(
      find.descendant(of: chip, matching: find.byType(Icon)),
      findsNothing,
    );
  });

  testWidgets("testing deeper, a test leaving a sector at the blank card's "
      "key shows it as that sector's last key", (tester) async {
    final h = await _started(
      tester,
      setUp: (d) => d.onStop = readerRound(
        [...threeKeys(), line(9, 9, sector: 14, uid: _cuid)],
        [authLine(0, 'A', failed: 6), authLine(14, 'A', failed: 2)],
      ),
    );
    await tester.tap(find.text(l10n.rkwDone));
    await _settle(tester);
    // Blank keys are a deeper test's.
    await tester.tap(find.text(l10n.rkwTestDeeper));
    await tester.pump();
    await tester.tap(find.text(l10n.rkwStartTesting));
    await _settle(tester);
    h.device.onStop = readerRound(const [], [authLine(14, 'A', ok: 1)]);

    await tester.tap(find.text(l10n.rkwNotOpened));
    await _settle(tester);

    expect(find.text(l10n.rkwTestTitle(2)), findsOneWidget);
    expect(_onScreen('FFFFFFFFFFFF'), findsOneWidget);
    expect(_onScreen(l10n.rkwKeyOf(2, 2)), findsOneWidget);
    expect(_onScreen(keyHex(9)), findsNothing);
  });

  testWidgets('a test ended on the Flipper says so, and waits for the answer', (
    tester,
  ) async {
    final h = await _testing(tester);

    h.device.endOnFlipper(EmulationEnd.closed);
    await _settle(tester);

    expect(find.text(l10n.rkwTestEnded), findsOneWidget);
    expect(find.text(l10n.rkwTestHint), findsNothing);
    expect(
      find.widgetWithText(CheckLine, l10n.rkwVerdictEnded),
      findsOneWidget,
      reason:
          'said where the reader would be, on firmware that does not '
          'follow it',
    );
    expect(find.text(l10n.rkwVerdictWaiting), findsNothing);
    expect(find.text(l10n.rkwScreenStopped), findsOneWidget);
    expect(find.text(l10n.rkwScreenEmulating), findsNothing);
    await tester.tap(find.text(l10n.rkwNotOpened));
    await _settle(tester);
    expect(find.text(l10n.rkwTestTitle(2)), findsOneWidget);
    expect(find.text(l10n.rkwTestHint), findsOneWidget);
  });

  testWidgets('stopping the tests stops the emulation, and going on runs '
      'the stopped test again', (tester) async {
    final h = await _testing(tester);
    await tester.tap(find.text(l10n.rkwNotOpened));
    await _settle(tester);
    final stops = h.device.stops;

    await tester.tap(find.text(l10n.rkwStopTesting));
    await _settle(tester);

    expect(h.device.stops, stops + 1);
    expect(find.text(l10n.rkwStoppedTitle), findsOneWidget);
    expect(find.text(l10n.rkwStoppedHint(1, 2)), findsOneWidget);
    expect(find.text(l10n.rkwStepStopped(2)), findsOneWidget);
    expect(tester.widget<StepStrip>(find.byType(StepStrip)).current, 2);
    expect(find.text(l10n.rkwHistoryTitle), findsOneWidget);
    expect(_onScreen(l10n.rkwScreenSlotsTitle), findsOneWidget);
    expect(find.text(l10n.rkwCaptureAgain), findsOneWidget);

    await tester.tap(find.text(l10n.rkwKeepTesting));
    await _settle(tester);
    expect(find.text(l10n.rkwTestTitle(2)), findsOneWidget);
  });

  testWidgets('a link lost in a round says so, and runs it again', (
    tester,
  ) async {
    final h = await _testing(tester);

    h.device.endOnFlipper(EmulationEnd.linkLost);
    await _settle(tester);

    expect(find.text(l10n.rkwErrorLinkLost), findsOneWidget);
    await tester.tap(find.text(l10n.commonRetry));
    await _settle(tester);
    expect(find.text(l10n.rkwTestTitle(1)), findsOneWidget);
  });

  testWidgets('a test the reader missed says so', (tester) async {
    final h = await _testing(tester);
    h.device.onStop = readerRound(const [], const []);

    await tester.tap(find.text(l10n.rkwNotOpened));
    await _settle(tester);

    expect(find.text(l10n.rkwTestTitle(1)), findsOneWidget);
    expect(find.text(l10n.rkwReaderMissed), findsOneWidget);
    final missed = find.text(l10n.rkwReaderMissed);
    expect(
      tester.widget<Text>(missed).style?.color,
      tester.element(missed).appColors.danger,
      reason: 'a warning, not the usual hint',
    );

    h.device.endOnFlipper(EmulationEnd.closed);
    await _settle(tester);
    final ended = find.text(l10n.rkwTestEnded);
    expect(
      tester.widget<Text>(ended).style?.color,
      isNot(tester.element(ended).appColors.danger),
      reason: 'what is left to do, not what went wrong',
    );
  });

  testWidgets('a test answers to O and N, and repeats unanswered', (
    tester,
  ) async {
    final h = await _testing(tester);
    expect(find.byType(KeyCap), findsNothing, reason: 'a phone');

    await tester.tap(find.text(l10n.rkwRepeatTest));
    await _settle(tester);
    expect(h.device.starts, 3);
    expect(find.text(l10n.rkwTestTitle(1)), findsOneWidget);
    expect(find.text(l10n.rkwHistoryTitle), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await _settle(tester);
    expect(find.text(l10n.rkwTestTitle(2)), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
    await _settle(tester);
    expect(find.text(l10n.rkwOpenedHeading(2)), findsOneWidget);
  });

  group('testing deeper', () {
    testWidgets('the switch says what the tests will try, and its (i) sets '
        'off and on side by side', (tester) async {
      await _started(
        tester,
        setUp: (d) => d.onStop = _reader(threeKeys(), failed: 6),
      );
      await tester.tap(find.text(l10n.rkwDone));
      await _settle(tester);

      bool on() => tester.widget<Switch>(find.byType(Switch)).value;
      expect(on(), isFalse);
      expect(find.text(l10n.rkwDeeperOff), findsOneWidget);
      expect(find.text(l10n.rkwDeeperOn), findsNothing);

      await tester.tap(find.byTooltip(l10n.rkwTestDeeperInfo));
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      for (final text in [
        l10n.rkwModeOff,
        l10n.rkwDeeperOff,
        l10n.rkwModeOn,
        l10n.rkwDeeperOn,
        l10n.rkwTestDeeperBody,
      ]) {
        expect(
          find.descendant(of: dialog, matching: find.text(text)),
          findsOneWidget,
          reason: text,
        );
      }
      await tester.tap(find.text(l10n.commonGotIt));
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(on(), isFalse, reason: 'the (i) leaves the switch be');

      await tester.tap(find.text(l10n.rkwTestDeeper));
      await tester.pump();
      expect(on(), isTrue, reason: 'the whole card takes the tap');
      expect(find.text(l10n.rkwDeeperOn), findsOneWidget);
      expect(find.text(l10n.rkwDeeperOff), findsNothing);
    });

    /// The reader under key 3 going on to sector 1 and refusing it.
    void Function(Map<String, String>) onToSector1() => readerRound(
      [line(5, 5, sector: 1, uid: _cuid)],
      [authLine(0, 'A', ok: 1), authLine(1, 'A', failed: 2)],
    );

    testWidgets('once the tests ran out, Test deeper goes on, and a finished '
        "test's keys are chips in the colour of what the reader made of each", (
      tester,
    ) async {
      final h = await _testing(tester);
      h.device.onStop = onToSector1();
      await tester.tap(find.text(l10n.rkwNotOpened));
      await _settle(tester);
      h.device.onStop = _reader(const [], failed: 1);
      for (var i = 0; i < 2; i++) {
        expect(find.text(l10n.rkwTestDeeper), findsNothing);
        await tester.tap(find.text(l10n.rkwNotOpened));
        await _settle(tester);
      }

      Finder mark(String label) =>
          find.byWidgetPredicate((w) => w is Icon && w.semanticLabel == label);
      expect(find.text('1A FFFFFFFFFFFF'), findsOneWidget);
      expect(mark(l10n.rkwSlotAccepted), findsOneWidget);
      expect(mark(l10n.rkwSlotRefused), findsNWidgets(3));
      final colors = tester.element(find.text(l10n.rkwHistoryTitle)).appColors;
      Color chip(String label) {
        final box = find.ancestor(
          of: mark(label).first,
          matching: find.byType(Container),
        );
        final decoration = tester.widget<Container>(box.first).decoration;
        return (decoration! as BoxDecoration).color!.withValues(alpha: 1);
      }

      expect(chip(l10n.rkwSlotAccepted), colors.success);
      expect(chip(l10n.rkwSlotRefused), colors.danger);

      await tester.tap(find.text(l10n.rkwTestDeeper));
      await _settle(tester);

      expect(find.text(l10n.rkwTestTitle(4)), findsOneWidget);
      expect(_onScreen(keyHex(5)), findsOneWidget);
    });

    testWidgets('back at a test that opened, Test deeper is what comes next', (
      tester,
    ) async {
      final h = await _opened(tester);
      h.device.onStop = onToSector1();
      await tester.tap(find.text(l10n.rkwKeepTesting));
      await _settle(tester);
      await tester.tap(find.text(l10n.rkwNotOpened));
      await _settle(tester);
      h.device.onStop = _reader(const [], failed: 1);
      await tester.tap(find.text(l10n.rkwNotOpened));
      await _settle(tester);
      expect(find.text(l10n.rkwKeepTesting), findsNothing);

      await tester.tap(find.text(l10n.rkwTestDeeper));
      await _settle(tester);

      expect(find.text(l10n.rkwTestTitle(4)), findsOneWidget);
    });
  });

  testWidgets('the test controls take the app action look', (tester) async {
    await _testing(tester);
    final colors = tester.element(find.text(l10n.rkwRepeatTest)).appColors;

    for (final (icon, text) in [
      (Icons.replay_rounded, l10n.rkwRepeatTest),
      (Icons.stop_circle_outlined, l10n.rkwStopTesting),
    ]) {
      final button = find.ancestor(
        of: find.text(text),
        matching: find.bySubtype<TextButton>(),
      );
      expect(
        find.descendant(of: button, matching: find.byIcon(icon)),
        findsOneWidget,
        reason: text,
      );
      expect(
        IconTheme.of(tester.element(find.byIcon(icon))).color,
        colors.accent,
        reason: '$text: an accent glyph',
      );
      expect(
        DefaultTextStyle.of(tester.element(find.text(text))).style.color,
        colors.textPrimary,
        reason: '$text: a plain label',
      );
    }
  });

  testWidgets('on a desktop, the answers show their keys', (tester) async {
    await _testing(tester);

    expect(
      find.descendant(
        of: find.byType(FilledButton),
        matching: find.widgetWithText(KeyCap, 'O'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(OutlinedButton),
        matching: find.widgetWithText(KeyCap, 'N'),
      ),
      findsOneWidget,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('every test done says how many, and captures again', (
    tester,
  ) async {
    final h = await _testing(tester);
    for (var i = 0; i < 3; i++) {
      expect(
        _onScreen(l10n.rkwNextNone),
        i == 2 ? findsOneWidget : findsNothing,
      );
      await tester.tap(find.text(l10n.rkwNotOpened));
      await _settle(tester);
    }
    expect(find.text(l10n.rkwAllTested(3)), findsOneWidget);
    expect(_onScreen(l10n.rkwScreenSlotsTitle), findsOneWidget);
    for (final id in [1, 2, 3]) {
      expect(_onScreen(keyHex(id)), findsOneWidget);
    }
    expect(find.text(l10n.rkwHistoryShut), findsNWidgets(3));

    await tester.tap(find.text(l10n.rkwCaptureAgain));
    await _settle(tester);

    expect(find.text(l10n.rkwHoldStill), findsOneWidget);
    expect(h.device.emulated(0), 'FFFFFFFFFFFF');
  });

  testWidgets('no reader is said', (tester) async {
    await _started(
      tester,
      setUp: (d) => d.onStop = readerRound(const [], const []),
    );

    await tester.tap(find.text(l10n.rkwDone));
    await _settle(tester);

    expect(find.text(l10n.rkwNoReader), findsOneWidget);
    expect(find.text(l10n.rkwCaptureAgain), findsOneWidget);
  });

  testWidgets('a sector with no key and one reached only nested say so', (
    tester,
  ) async {
    await _started(
      tester,
      setUp: (d) => d.onStop = readerRound(
        [line(1, 2, uid: _cuid)],
        [authLine(0, 'A', failed: 2), authLine(14, 'B', nested: 1)],
      ),
    );

    await tester.tap(find.text(l10n.rkwDone));
    await _settle(tester);

    expect(find.text(l10n.rkwNoCandidate), findsOneWidget);
    expect(find.text(l10n.rkwSlotNoKeys), findsNWidgets(2));
    expect(find.text(l10n.rkwNestedOnly), findsOneWidget);
  });

  testWidgets('a key under test says where it came from short', (tester) async {
    await _started(
      tester,
      recoverer: FakeReaderCrack(
        onAttack: (n) => n == 2 ? throw StateError('engine crashed') : null,
      ),
      setUp: (d) => d.onStop = readerRound(threeKeys(), [
        authLine(0, 'A', failed: 6),
        authLine(14, 'B', nested: 1),
      ]),
    );
    await tester.tap(find.text(l10n.rkwDone));
    await _settle(tester);
    await tester.tap(find.text(l10n.rkwStartTesting));
    await _settle(tester);

    expect(_onScreen(l10n.rkwCrackFailed), findsOneWidget, reason: '0A');
    expect(_onScreen(l10n.rkwNestedOnly), findsOneWidget, reason: '14B');
  });

  testWidgets('a crack that failed is said, by its sector key', (tester) async {
    await _started(
      tester,
      recoverer: FakeReaderCrack(
        onAttack: (_) => throw StateError('engine crashed'),
      ),
      setUp: (d) => d.onStop = _reader(threeKeys(), failed: 6),
    );

    await tester.tap(find.text(l10n.rkwDone));
    await _settle(tester);

    expect(find.text(l10n.rkwCrackFailed), findsOneWidget);
    expect(find.text(l10n.rkwNoCandidate), findsOneWidget);
  });

  testWidgets('getting the Flipper ready is not said to be reading a round', (
    tester,
  ) async {
    await _started(tester, setUp: (d) => d.holdWrite = Completer());

    expect(find.text(l10n.rkwStarting), findsOneWidget);
    expect(find.text(l10n.rkwWorking), findsNothing);
  });

  group('a test the Flipper reports live', () {
    Future<_Harness> testing(WidgetTester tester) async {
      final h = await _started(
        tester,
        setUp: (d) => d
          ..streams = true
          ..onStop = readerRound(
            [...threeKeys(), line(9, 9, sector: 14, uid: _cuid)],
            [authLine(0, 'A', failed: 6), authLine(14, 'A', failed: 2)],
          ),
      );
      await tester.tap(find.text(l10n.rkwStopNow));
      await _settle(tester);
      await tester.tap(find.text(l10n.rkwStartTesting));
      await _settle(tester);
      return h;
    }

    testWidgets('says what the reader made of each key, and what follows', (
      tester,
    ) async {
      final h = await testing(tester);
      expect(find.text(l10n.rkwVerdictWaiting), findsOneWidget);
      expect(_heardAsItComes(find.text(l10n.rkwVerdictWaiting)), findsWidgets);
      expect(_verdictWords(tester), [
        l10n.rkwScreenEmulating,
        l10n.rkwSlotWaiting,
        l10n.rkwSlotWaiting,
      ]);
      expect(_onScreen(l10n.rkwNextIfShut('0A ${keyHex(2)}')), findsOneWidget);

      h.device.pushLive(liveFailed(1));
      await tester.pump();
      expect(find.text(l10n.rkwVerdictWaiting), findsNothing);
      expect(find.text(l10n.rkwVerdictRefused('0A')), findsOneWidget);
      expect(_verdictWords(tester), [
        l10n.rkwScreenEmulating,
        l10n.rkwSlotRefused,
        l10n.rkwSlotWaiting,
      ]);
      expect(
        _onScreen(l10n.rkwNextIfShut('0A ${keyHex(2)}')),
        findsOneWidget,
        reason: 'refused at 0A: no other test of its key would get further',
      );

      h.device.pushLive('Sec 14 key A ok');
      await tester.pump();
      expect(find.text(l10n.rkwVerdictAccepted('14A')), findsOneWidget);
      expect(find.text(l10n.rkwVerdictRefused('0A')), findsOneWidget);

      h.device.holdRead = Completer<void>();
      await tester.tap(find.text(l10n.rkwNotOpened));
      await _settle(tester);
      expect(_verdictWords(tester), [
        l10n.rkwSlotRefused,
        l10n.rkwSlotAccepted,
      ], reason: 'the test as it ended, while read back');
      expect(_onScreen(l10n.rkwScreenTestKeys), findsOneWidget);

      h.device
        ..holdRead!.complete()
        ..holdRead = null
        ..holdWrite = Completer<void>();
      await _settle(tester);
      expect(_onScreen(keyHex(2)), findsOneWidget);
      expect(_onScreen(keyHex(3)), findsNothing);
      expect(
        _verdictWords(tester),
        isEmpty,
        reason: 'the next test, before it runs',
      );
      expect(tester.widget<StepStrip>(find.byType(StepStrip)).current, 2);

      h.device.holdWrite!.complete();
      await _settle(tester);
      expect(find.text(l10n.rkwTestTitle(2)), findsOneWidget);
      expect(_verdictWords(tester), [
        l10n.rkwScreenEmulating,
        l10n.rkwSlotWaiting,
        l10n.rkwSlotWaiting,
      ]);
    });

    testWidgets('a test ended on the Flipper waits for the reader no more', (
      tester,
    ) async {
      final h = await testing(tester);
      h.device.pushLive(liveFailed(1));
      await tester.pump();

      h.device.endOnFlipper(EmulationEnd.closed);
      await _settle(tester);

      expect(find.text(l10n.rkwVerdictWaiting), findsNothing);
      expect(find.text(l10n.rkwVerdictRefused('0A')), findsOneWidget);
      final ended = find.widgetWithText(CheckLine, l10n.rkwVerdictEnded);
      expect(tester.widget<CheckLine>(ended).state, CheckState.stopped);
      expect(_heardAsItComes(ended), findsWidgets);
    });

    testWidgets('an opened test keeps what the reader made of its keys, the '
        'untried ones said so', (tester) async {
      final h = await testing(tester);
      h.device.pushLive('Sec 0 key A ok');
      await tester.pump();

      await tester.tap(find.text(l10n.rkwItOpened));
      await _settle(tester);

      expect(_verdictWords(tester), [
        l10n.rkwScreenStopped,
        l10n.rkwSlotAccepted,
        l10n.rkwSlotNotTried,
      ]);
    });
  });

  group('a capture the Flipper reports live', () {
    String pass() => [
      for (final id in [1, 2, 3]) liveFailed(id),
    ].join('\n');

    Future<_Harness> live(WidgetTester tester) => _started(
      tester,
      setUp: (d) => d
        ..streams = true
        ..onStop = _reader(threeKeys(), failed: 6),
    );

    testWidgets("shows the reader's tries and the keys found, then stops by "
        'itself', (tester) async {
      final h = await live(tester);
      expect(
        find.text(l10n.rkwLiveHint(ReaderKeyWizard.liveSettle.inSeconds)),
        findsOneWidget,
      );
      expect(find.text(l10n.rkwLiveSearching), findsOneWidget);
      expect(find.text(l10n.rkwCheckWaitReader), findsOneWidget);
      expect(_bar(tester), isNull);
      expect(find.text(l10n.rkwScreenEmulating), findsOneWidget);
      expect(_onScreen(l10n.rkwScreenNone), findsOneWidget, reason: 'tries');
      expect(_onScreen(l10n.rkwLiveNoKeys), findsOneWidget);
      expect(_onScreen('11 11 11 11'), findsOneWidget);
      expect(
        _onScreen(l10n.rkwScreenBlankOf(l10n.rkwCardType('1K'))),
        findsOneWidget,
      );

      await tester.pump(const Duration(seconds: 3));
      expect(find.text('0:03'), findsOneWidget, reason: 'beside the bar');

      h.device.pushLive(pass());
      await _settle(tester);
      expect(find.text(l10n.rkwLiveListening), findsOneWidget);
      expect(find.text(l10n.rkwCheckReaderFound(3)), findsOneWidget);
      expect(find.text(l10n.rkwCheckRecovered(0, 1)), findsOneWidget);
      expect(_onScreen(l10n.rkwSlotShort('0', 'A')), findsOneWidget);
      expect(_onScreen('3'), findsOneWidget, reason: 'its tries');
      expect(_onScreen(l10n.rkwLiveNoKeys), findsOneWidget, reason: 'no key');
      expect(_onScreen(l10n.rkwScreenNone), findsNothing, reason: 'tries');
      expect(_bar(tester), isNull, reason: 'an empty bar would read as stuck');
      expect(_ticks, findsNothing);
      expect(_nextTry, findsOneWidget);
      expect(find.byIcon(Icons.check_circle), findsOneWidget, reason: 'reader');
      expect(
        find.text(l10n.rkwCheckSettling(ReaderKeyWizard.liveSettle.inSeconds)),
        findsNothing,
      );

      // A second auth: the reader-found time keeps the first's.
      await tester.pump(const Duration(seconds: 1));

      h.device.pushLive(pass());
      await _settle(tester);
      expect(
        [
          for (final id in [1, 2, 3])
            tester.getCenter(_onScreen(keyHex(id))).dy,
        ],
        orderedEquals(
          [
            for (final id in [1, 2, 3])
              tester.getCenter(_onScreen(keyHex(id))).dy,
          ]..sort(),
        ),
        reason: 'in the order tried',
      );
      expect(_nextTry, findsNothing, reason: 'its key found');
      expect(find.text(l10n.rkwStageAllFound), findsOneWidget);
      expect(find.text(l10n.rkwCheckRecovered(1, 1)), findsOneWidget);
      expect(_bar(tester), 1);
      expect(_ticks, findsOneWidget);
      expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
      expect(find.text(l10n.rkwCheckReaderFound(3)), findsOneWidget);
      expect(
        find.text(l10n.rkwCheckSettling(ReaderKeyWizard.liveSettle.inSeconds)),
        findsOneWidget,
      );

      await tester.pump(ReaderKeyWizard.liveSettle);
      await _settle(tester);
      expect(find.text(l10n.rkwCapturedTitle(3)), findsOneWidget);
      expect(
        find.text(l10n.rkwCheckSettled(ReaderKeyWizard.liveSettle.inSeconds)),
        findsOneWidget,
      );
      final steps = tester.widget<StepStrip>(find.byType(StepStrip));
      expect((steps.current, steps.currentDone), (1, true));
      expect(steps.labels[1], l10n.rkwStepCaptureDone(3));
      expect(find.text(l10n.rkwCheckReaderFound(3)), findsOneWidget);
      expect(find.text(l10n.rkwScreenStopped), findsOneWidget);
      expect(_onScreen(keyHex(3)), findsOneWidget, reason: 'still on screen');
      expect(find.text('0:06'), findsOneWidget);

      await tester.tap(find.text(l10n.rkwStartTesting));
      await _settle(tester);
      expect(find.text(l10n.rkwTestTitle(1)), findsOneWidget);
    });

    testWidgets('fills its bar by the sector keys recovered', (tester) async {
      final h = await live(tester);
      // Keys of its own for 0A: one of 14A's would open its tries too.
      String pass(int sector) => [
        for (final id in sector == 0 ? [4, 5, 6] : [1, 2, 3])
          liveFailed(id, sector: sector),
      ].join('\n');

      h.device
        ..pushLive(pass(14))
        ..pushLive(pass(0))
        // No key to find for these: one opened blank, one reached nested.
        ..pushLive('Sec 2 key A ok\nSec 1 key B nested_failed');
      await _settle(tester);
      h.device.pushLive(pass(14));
      await _settle(tester);

      expect(find.text(l10n.rkwCheckRecovered(1, 2)), findsOneWidget);
      expect(_bar(tester), 0.5);
      expect(_nextTry, findsOneWidget, reason: '0A alone has one to come');
      expect(_ticks, findsOneWidget, reason: '14A only');

      h.device.pushLive(pass(0));
      await _settle(tester);
      expect(find.text(l10n.rkwCheckRecovered(2, 2)), findsOneWidget);
      expect(_bar(tester), 1);
      expect(_ticks, findsNWidgets(2));
      await tester.pump(ReaderKeyWizard.liveSettle);
      await _settle(tester);
    });

    testWidgets('stopped early, says so and keeps what it has', (tester) async {
      final h = await live(tester);
      h.device.pushLive(pass());
      await _settle(tester);
      await tester.pump(const Duration(seconds: 5));
      expect(_nextTry, findsOneWidget);

      await tester.tap(find.text(l10n.rkwStopNow));
      await _settle(tester);

      expect(find.text(l10n.rkwCheckStopped), findsOneWidget);
      expect(_nextTry, findsNothing, reason: 'no try to come');
      expect(h.device.stops, 1);
      await tester.tap(find.text(l10n.rkwCaptureAgain));
      await _settle(tester);
      expect(h.device.starts, 2);
      expect(find.text(l10n.rkwCheckWaitReader), findsOneWidget);
      expect(find.text('0:00'), findsOneWidget, reason: 'a clock of its own');
    });

    testWidgets('left, stops once and starts nothing more', (tester) async {
      final h = await live(tester);
      h.device
        ..pushLive(pass())
        ..pushLive(pass());
      await _settle(tester);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(ReaderKeyWizard.readerQuietAfter);
      await _settle(tester);

      expect(h.device.stops, 1);
      expect(h.device.starts, 1);
    });

    testWidgets('says when the reader is quiet', (tester) async {
      await live(tester);

      await tester.pump(ReaderKeyWizard.readerQuietAfter);

      expect(
        find.text(
          l10n.rkwLiveQuiet(ReaderKeyWizard.readerQuietAfter.inSeconds),
        ),
        findsOneWidget,
      );
    });

    testWidgets('on firmware before it, is the capture ended by hand', (
      tester,
    ) async {
      await _started(tester);

      expect(find.text(l10n.rkwHoldStillHint), findsOneWidget);
      expect(find.text(l10n.rkwLiveSearching), findsNothing);
      expect(find.text(l10n.rkwStageEmulating), findsOneWidget);
      expect(find.text(l10n.rkwStopNow), findsNothing);
      expect(find.text(l10n.rkwScreenCardCaption), findsOneWidget);
      expect(find.text(l10n.rkwScreenEmulating), findsOneWidget);
      expect(_bar(tester), isNull);

      await tester.pump(const Duration(seconds: 61));
      expect(find.text('1:01'), findsOneWidget, reason: 'beside the bar');
    });
  });

  testWidgets('leaving the page stops the emulation', (tester) async {
    final h = await _started(tester);
    expect(h.device.emulating, isNotNull);

    await tester.pumpWidget(const SizedBox());
    await _settle(tester);

    expect(h.device.stops, 1);
  });

  group('Save', () {
    testWidgets('names the card in place, offering its UID, and says where '
        'it went', (tester) async {
      final h = await _opened(tester);
      expect(tester.widget<TextField>(_nameField).controller!.text, '11111111');
      expect(find.text('/ext/nfc/11111111.nfc'), findsOneWidget);
      expect(_onScreen(l10n.rkwScreenOpenedKeys), findsOneWidget);
      expect(_onScreen(l10n.rkwScreenTestKeys), findsNothing);
      final writes = h.device.writes;

      await _saveAs(tester, ' door.nfc ');

      expect(h.device.files.keys, contains('/ext/nfc/door.nfc'));
      expect(
        MfcDump.parse(h.device.files['/ext/nfc/door.nfc']!)
            .keyOf(0, MfcKeyType.a),
        keyHex(3),
      );
      expect(h.device.writes, writes + 1);
      expect(find.text(l10n.rkwSaved('door')), findsOneWidget);
      expect(find.text(l10n.rkwSavedHint('door')), findsOneWidget);
      expect(find.text('/ext/nfc/door.nfc'), findsOneWidget);
      expect(_nameField, findsNothing);
      final steps = tester.widget<StepStrip>(find.byType(StepStrip));
      expect((steps.current, steps.currentDone), (3, true));
      expect(steps.labels[3], l10n.rkwStepSaved);
      expect(find.text(l10n.rkwHistoryTitle), findsOneWidget);
    });

    testWidgets('never over a file, says when it fails, and forgets it as '
        'the name changes', (tester) async {
      final h = await _opened(tester);
      h.device.files['/ext/nfc/door.nfc'] = 'mine';

      await _saveAs(tester, 'door');
      expect(_nameError(tester), l10n.rkwSaveExists);
      expect(h.device.files['/ext/nfc/door.nfc'], 'mine');
      expect(_nameField, findsOneWidget, reason: 'nothing saved');

      await tester.enterText(_nameField, 'door2');
      await tester.pump();
      expect(_nameError(tester), isNull);

      h.device.failWrites = true;
      await _saveAs(tester, 'door2');
      expect(_nameError(tester), l10n.rkwErrorStorage);
      expect(find.text(l10n.rkwStepSaved), findsNothing);
    });

    testWidgets('refuses a name the Flipper would, and an empty one '
        'quietly', (tester) async {
      await _opened(tester);

      await tester.enterText(_nameField, 'a/b');
      await tester.pump();
      expect(_nameError(tester), isNotNull);
      expect(_press(tester, l10n.rkwSave), isNull);

      await tester.enterText(_nameField, ' .nfc');
      await tester.pump();
      expect(_nameError(tester), isNull);
      expect(_press(tester, l10n.rkwSave), isNull);
      expect(find.textContaining('/ext/nfc/'), findsNothing);

      await tester.enterText(_nameField, 'gate');
      await tester.pump();
      expect(_press(tester, l10n.rkwSave), isNotNull);
    });

    testWidgets('saves on Enter', (tester) async {
      final h = await _opened(tester);

      await tester.enterText(_nameField, 'gate');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);

      expect(h.device.files.keys, contains('/ext/nfc/gate.nfc'));
    });

    testWidgets('holds the name while it saves', (tester) async {
      final h = await _opened(tester);
      h.device.holdWrite = Completer();
      final writes = h.device.writes;
      expect(_keepTesting(tester), isNotNull);

      await tester.enterText(_nameField, 'gate');
      await tester.pump();
      await tester.tap(find.text(l10n.rkwSave));
      await tester.tap(find.text(l10n.rkwSave), warnIfMissed: false);
      await _settle(tester);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(_press(tester, l10n.rkwSave), isNull);
      expect(tester.widget<TextField>(_nameField).readOnly, isTrue);
      expect(_keepTesting(tester), isNull, reason: 'its outcome unseen');

      h.device.holdWrite!.complete();
      await _settle(tester);
      expect(find.text(l10n.rkwSaved('gate')), findsOneWidget);
      expect(h.device.writes, writes + 1, reason: 'two taps, one save');
    });

    testWidgets('renames, or leaves the name be', (tester) async {
      final h = await _opened(tester);
      await _saveAs(tester, 'door.NFC');
      expect(h.device.files.keys, contains('/ext/nfc/door.nfc'));

      await tester.tap(find.text(l10n.rkwRename));
      await tester.pump();
      expect(tester.widget<TextField>(_nameField).controller!.text, 'door');
      expect(find.text(l10n.rkwKeepTesting), findsNothing);
      await tester.tap(find.text(l10n.commonCancel));
      await tester.pump();
      expect(find.text(l10n.rkwSaved('door')), findsOneWidget);

      await tester.tap(find.text(l10n.rkwRename));
      await tester.pump();
      await _saveAs(tester, 'gate', button: l10n.rkwRename);

      expect(find.text(l10n.rkwSaved('gate')), findsOneWidget);
      expect(h.device.files.keys, contains('/ext/nfc/gate.nfc'));
      expect(h.device.files.keys, isNot(contains('/ext/nfc/door.nfc')));
    });

    testWidgets('a rename refused stays open with the reason', (tester) async {
      final h = await _opened(tester);
      await _saveAs(tester, 'door');
      h.device.files['/ext/nfc/gate.nfc'] = 'mine';

      await tester.tap(find.text(l10n.rkwRename));
      await tester.pump();
      await _saveAs(tester, 'gate', button: l10n.rkwRename);

      expect(_nameError(tester), l10n.rkwSaveExists);
      expect(find.text(l10n.rkwRename), findsOneWidget);
      expect(h.device.files['/ext/nfc/door.nfc'], isNotNull);
    });

    testWidgets('Done leaves the wizard', (tester) async {
      await _opened(tester, overHome: true);
      await _saveAs(tester, 'door');

      await tester.tap(find.text(l10n.rkwSavedDone));
      await tester.pumpAndSettle();

      expect(find.byType(ReaderKeyWizardPage), findsNothing);
      expect(find.text('home'), findsOneWidget);
    });

    testWidgets('a card opened to later is named afresh', (tester) async {
      await _opened(tester);
      await tester.enterText(_nameField, 'door');
      await tester.pump();

      await tester.tap(find.text(l10n.rkwKeepTesting));
      await _settle(tester);
      await tester.tap(find.text(l10n.rkwItOpened));
      await _settle(tester);

      expect(find.text(l10n.rkwOpenedHeading(2)), findsOneWidget);
      expect(tester.widget<TextField>(_nameField).controller!.text, '11111111');
    });
  });

  group('a failure', () {
    testWidgets('that may pass is said, with a retry', (tester) async {
      final h = await _started(
        tester,
        setUp: (d) => d.refuse = EmulateError.busy,
      );

      expect(find.text(l10n.rkwErrorBusy), findsOneWidget);
      expect(_heardAsItComes(find.text(l10n.rkwErrorBusy)), findsWidgets);

      h.device.refuse = null;
      await tester.tap(find.text(l10n.commonRetry));
      await _settle(tester);
      expect(find.text(l10n.rkwHoldStill), findsOneWidget);
    });

    testWidgets('of the firmware is said, without a retry', (tester) async {
      await _started(tester, setUp: (d) => d.refuseLog = true);

      expect(find.text(l10n.rkwErrorFirmware), findsOneWidget);
      expect(find.text(l10n.commonRetry), findsNothing);
    });

    testWidgets('that will not pass is said, without one', (tester) async {
      final h = await _started(
        tester,
        recoverer: FakeReaderCrack(
          onAttack: (_) => throw const NativeEngineUnavailable('no library'),
        ),
        setUp: (d) => d.onStop = _reader(threeKeys(), failed: 6),
      );
      await tester.tap(find.text(l10n.rkwDone));
      await _settle(tester);

      expect(find.text(l10n.rkwErrorEngine), findsOneWidget);
      expect(find.text(l10n.commonRetry), findsNothing);
      expect(h.device.stops, 1);
    });
  });
}
