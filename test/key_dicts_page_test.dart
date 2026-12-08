// The Key Dictionaries tool end to end over an in-memory card: which
// dictionaries it offers, what a row says, and that an edit made on screen is
// the file on the card a second later.
import 'package:flipperlib/flipperlib.dart' show FlipperClient;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/key_dicts/key_dicts_page.dart';
import 'package:qunleashed/pages/tools/key_dicts/kinds.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';

import 'key_dict_fakes.dart';

/// A client nothing may touch: the page is given its device directly.
class _NoClient implements FlipperClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _mfc = KeyDictKind.mfClassic.paths;
final _t5577 = KeyDictKind.t5577.paths;

const _a = 'A0A1A2A3A4A5';
const _b = 'B0B1B2B3B4B5';

Future<void> _pump(WidgetTester tester, FakeKeyDictDevice device) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      theme: buildAppTheme(Brightness.dark, const Color(0xFFFF8A00)),
      home: KeyDictsPage(
        client: _NoClient(),
        device: device,
        cache: FakeBuiltInCache(),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _open(WidgetTester tester, String title) async {
  await tester.tap(find.text(title));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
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
    expect(find.textContaining('2 in your list'), findsOneWidget);
    expect(find.textContaining('Your list is empty'), findsOneWidget);
  });

  testWidgets('a key also in the built-in list says so; a bad line says why', (
    tester,
  ) async {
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
    expect(find.text('also built-in'), findsOneWidget, reason: 'A, not B');
    expect(find.text('The Flipper skips this line'), findsOneWidget);
    expect(find.text('Yours · 3'), findsOneWidget);
    expect(find.text('Built-in · 1'), findsOneWidget);
  });

  testWidgets(
    'a key added on screen is at the top of the file a second later',
    (tester) async {
      final device = FakeKeyDictDevice({_mfc.user: '$_a\n'});
      await _pump(tester, device);
      await _open(tester, 'MIFARE Classic');

      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'b0:b1:b2 b3b4b5');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      // Not pumpAndSettle: the "Saving…" spinner never settles, and settling
      // would run the save's own timer out.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('B0B1 B2B3 B4B5'), findsOneWidget);
      expect(device.count('replace'), 0, reason: 'not yet');

      await tester.pump(const Duration(milliseconds: 600));
      expect(device.text(_mfc.user), '$_b\n$_a\n');
      expect(find.text('Saved on the Flipper'), findsOneWidget);
    },
  );

  testWidgets('a key already in the list cannot be added twice', (
    tester,
  ) async {
    await _pump(tester, FakeKeyDictDevice({_mfc.user: '$_a\n'}));
    await _open(tester, 'MIFARE Classic');

    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, _a.toLowerCase());
    await tester.pump();

    expect(find.text('Already in your list'), findsOneWidget);
    final add = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Add'),
    );
    expect(add.onPressed, isNull);
  });

  testWidgets('a swipe deletes, and the notice puts it back', (tester) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');

    await tester.drag(find.text('A0A1 A2A3 A4A5'), const Offset(-600, 0));
    // The slide, then the row closing up: Dismissible calls back after both.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('A0A1 A2A3 A4A5'), findsNothing);

    await tester.tap(find.textContaining('Tap to undo'));
    await tester.pump();
    expect(find.text('A0A1 A2A3 A4A5'), findsOneWidget);

    await tester.pump(const Duration(seconds: 6));
    expect(
      device.count('replace'),
      0,
      reason: 'deleted and restored inside one burst: nothing to write',
    );
  });

  testWidgets('a save the Flipper refuses is on screen, with Retry', (
    tester,
  ) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n$_b\n'});
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');
    device.failNext['replace ${_mfc.user}'] = alreadyOpen();

    await tester.tap(find.byIcon(Icons.more_vert).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move to top'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(
      find.textContaining('the Flipper is using this list'),
      findsOneWidget,
    );
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(device.text(_mfc.user), '$_b\n$_a\n');
    expect(find.text('Saved on the Flipper'), findsOneWidget);
  });
}
