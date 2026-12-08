// The Key Dictionaries tool end to end over an in-memory card: which
// dictionaries it offers, what a row says, and that an edit made on screen is
// the file on the card a second later.
import 'dart:async';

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
const _c = 'C0C1C2C3C4C5';

const _aShown = 'A0A1 A2A3 A4A5';
const _bShown = 'B0B1 B2B3 B4B5';
const _cShown = 'C0C1 C2C3 C4C5';

Widget _app(Widget home) => MaterialApp(
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  theme: buildAppTheme(Brightness.dark, const Color(0xFFFF8A00)),
  home: home,
);

Widget _page(FakeKeyDictDevice device) => KeyDictsPage(
  client: _NoClient(),
  device: device,
  cache: FakeBuiltInCache(),
);

Future<void> _pump(WidgetTester tester, FakeKeyDictDevice device) async {
  await tester.pumpWidget(_app(_page(device)));
  await tester.pump();
}

/// The tool one screen in, as it is reached from the tools list, so that it
/// has somewhere to go back to.
Future<void> _pumpBehind(WidgetTester tester, FakeKeyDictDevice device) async {
  await tester.pumpWidget(
    _app(
      Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute<void>(builder: (_) => _page(device))),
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
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _moveToTop(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.more_vert).last);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Move to top'));
  await tester.pump();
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

  testWidgets('finds a dictionary whose name is listed in capitals', (
    tester,
  ) async {
    // On the card's FAT it is the same file, and the list reads it as such.
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n'})
      ..listedAs[_mfc.user] = _mfc.user.toUpperCase();
    await _pump(tester, device);

    expect(find.text('MIFARE Classic'), findsOneWidget);
    expect(find.textContaining('1 in your list'), findsOneWidget);
    expect(device.count('files'), 2, reason: 'each folder listed once');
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

    await _swipe(tester, find.text(_aShown));
    expect(find.text(_aShown), findsNothing);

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
    device.failNext['replace ${_mfc.user}'] = noAnswer();

    await _moveToTop(tester);
    await tester.pump(const Duration(seconds: 1));

    expect(
      find.textContaining('Not saved: the Flipper is busy'),
      findsOneWidget,
    );
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(device.text(_mfc.user), '$_b\n$_a\n');
    expect(find.text('Saved on the Flipper'), findsOneWidget);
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

  testWidgets('a built-in list the Flipper has open says so, and Retry reads '
      'it', (tester) async {
    final device = FakeKeyDictDevice({
      _mfc.user: '$_a\n',
      _mfc.system: '$_b\n',
    });
    device.failNext['readLarge ${_mfc.system}'] = noAnswer();
    await _pump(tester, device);
    await _open(tester, 'MIFARE Classic');

    await tester.tap(find.text('Built-in'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      find.text(
        'The Flipper did not answer. If it is running an attack with this list, retry once it is done.',
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(find.text(_bShown), findsOneWidget);
    expect(find.text('Built-in · 1'), findsOneWidget);
  });

  testWidgets('a T5577 password is added as a password', (tester) async {
    final device = FakeKeyDictDevice({_t5577.system: '51243648\n'});
    await _pump(tester, device);
    await _open(tester, 'T5577 passwords');

    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'aabbccdd');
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

    await tester.enterText(find.byType(TextField).last, 'D0D1D2D3D4D5');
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

    await tester.enterText(find.byType(TextField).last, 'D0D1D2D3D4D5');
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
    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final listed = device.count('files');

    await tester.fling(find.text('MIFARE Classic'), const Offset(0, 400), 1000);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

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

  testWidgets('a listing that failed with the Flipper gone says so, and '
      'Retry lists again', (tester) async {
    final device = FakeKeyDictDevice({_mfc.user: '$_a\n'})..alive = false;
    device.failNext['files /ext/nfc/assets'] = StateError('session ended');
    await _pump(tester, device);

    expect(
      find.text(
        'The Flipper was disconnected. Retry once it is connected '
        'again.',
      ),
      findsOneWidget,
    );

    device.alive = true;
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump();
    expect(find.text('MIFARE Classic'), findsOneWidget);
  });
}
