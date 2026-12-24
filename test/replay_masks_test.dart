// What a screen recording hides, over the widgets themselves: `replay_frame.dart`
// has how. ADR 0013 §6.4.
//
// Every case here is content that was, or could have been, on show in a
// recording while each rule was in place, because it was not where or not what
// the rule expected.
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:analyzer/dart/ast/ast.dart' show ClassDeclaration;
import 'package:flutter/cupertino.dart' show CupertinoMagnifier;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/appbar.dart';
import 'package:qunleashed/components/changelog_renderer.dart';
import 'package:qunleashed/components/hex_input/hex_cells_view.dart';
import 'package:qunleashed/components/hex_input/hex_input_controller.dart';
import 'package:qunleashed/components/hex_input/hex_pad.dart';
import 'package:qunleashed/components/hex_slots.dart';
import 'package:qunleashed/components/icon.dart';
import 'package:qunleashed/components/sensitive_surface.dart';
import 'package:qunleashed/pages/archive/editor/hex/document.dart';
import 'package:qunleashed/pages/archive/editor/hex/inspector.dart';
import 'package:qunleashed/pages/archive/editor/hex/keypad.dart';
import 'package:qunleashed/pages/tools/paint/editor/controller.dart';
import 'package:qunleashed/pages/tools/paint/editor/painters.dart';
import 'package:qunleashed/pages/tools/paint/editor/widgets/frames_strip.dart';
import 'package:qunleashed/pages/tools/paint/virtual_display_session.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';
// ignore: implementation_imports
import 'package:super_native_extensions/src/drag_interaction/shadow_image.dart';
import 'package:super_native_extensions/widget_snapshot.dart';

import 'firmware_fixture.dart' show FakeFlipperClient;
import 'paint_controller_test.dart' show FakeDisplayClient;
import 'ratchet.dart' show mixinsNamed, parseUnit;
import 'replay_frame.dart';

Future<void> _pump(WidgetTester tester, Widget child) => tester.pumpWidget(
  ReplayFrame(
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      theme: buildAppTheme(Brightness.dark, Colors.orange),
      home: Scaffold(body: Center(child: child)),
    ),
  ),
);

Future<ui.Image> _picture() async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawColor(Colors.red, BlendMode.src);
  return recorder.endRecording().toImage(4, 4);
}

void main() {
  group('pictures', () {
    testWidgets('a dragged file\'s, which has its name on it', (tester) async {
      // What super_native_extensions puts in the overlay on a phone: a picture
      // of the label, and no text for any rule to find.
      final image = (await tester.runAsync(_picture))!;
      await _pump(
        tester,
        SizedBox(
          width: 200,
          height: 80,
          child: ShadowImage(
            image: WidgetSnapshot.image(image),
            shadowRadius: 0,
            shadowOpacity: 0,
          ),
        ),
      );
      expectHidden(tester, find.byType(ShadowImage));
    });

    testWidgets('but not the app\'s own', (tester) async {
      await _pump(
        tester,
        Column(
          children: [
            Image.asset('assets/img/bg.jpg', width: 40, height: 40),
            const QIcon(
              asset: 'assets/ic/fileformat/nfc.svg',
              color: Colors.white,
              size: 24,
            ),
          ],
        ),
      );
      // Until its picture is made there is nothing in it to mask.
      final drawn = find.descendant(
        of: find.byType(QIcon),
        matching: find.byType(RawImage),
      );
      for (var i = 0; i < 100 && drawn.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(drawn, findsOneWidget);
      expectShown(tester, find.byType(Image));
      expectShown(tester, find.byType(QIcon));
    });

    testWidgets('and a frame of a drawing', (tester) async {
      final display = FakeDisplayClient();
      final ctrl = PaintController(
        display: VirtualDisplaySession.forTest(display),
      );
      addTearDown(() async {
        ctrl.dispose();
        await display.close();
      });
      await _pump(
        tester,
        Builder(
          builder: (context) =>
              FramesSection(ctrl: ctrl, colors: context.appColors),
        ),
      );
      expectHidden(
        tester,
        find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is ThumbnailPainter,
        ),
      );
    });
  });

  testWidgets('the glass that enlarges the text under a cursor', (
    tester,
  ) async {
    // Both phones' are made of the one the rule names.
    await _pump(
      tester,
      const Column(children: [Magnifier(), CupertinoMagnifier()]),
    );
    expect(find.byType(RawMagnifier), findsNWidgets(2));
    expectHidden(tester, find.byType(RawMagnifier));

    await _pump(
      tester,
      const RawMagnifier(
        size: Size(100, 40),
        focalPointOffset: Offset(0, 60),
        magnificationScale: 1.25,
      ),
    );
    expectHidden(tester, find.byType(RawMagnifier));
  });

  // Read rather than pumped: it is a private part of the map page, which wants
  // a tile provider, a position stream and a Flipper to be built at all.
  test('the list of pins, with how far away each is', () {
    const path = 'lib/pages/archive/map/widgets/panel.dart';
    final panel = parseUnit(File(path).readAsStringSync(), path: path)
        .declarations
        .whereType<ClassDeclaration>()
        .singleWhere((c) => c.namePart.typeName.lexeme == '_MapPanel');
    expect(mixinsNamed(panel.withClause, 'SensitiveSurface'), hasLength(1));
  });

  group('text', () {
    testWidgets('of the app\'s own shows, wherever it is', (tester) async {
      await _pump(
        tester,
        Column(
          children: [
            Text(l10n.settingsTitle),
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: l10n.settingsTitle),
                  TextSpan(text: ' · ${l10n.navApps}'),
                ],
              ),
            ),
            TextButton(onPressed: () {}, child: Text(l10n.commonSave)),
            const Icon(Icons.settings),
          ],
        ),
      );
      expectShown(tester, find.byType(RichText));
    });

    testWidgets('of anybody else\'s does not, wherever it is', (tester) async {
      const name = 'office badge.nfc';
      await _pump(
        tester,
        Column(
          children: [
            const Text(name),
            TextButton(onPressed: () {}, child: const Text(name)),
            // A folder can be called what a page is.
            SensitiveText(l10n.settingsTitle),
            // What a screen reader says of it is the app's own.
            Text.rich(TextSpan(text: name, semanticsLabel: l10n.settingsTitle)),
            Text(name, semanticsLabel: l10n.settingsTitle),
            // One word of the app's own does not vouch for the next.
            Text.rich(
              TextSpan(
                text: l10n.settingsTitle,
                children: const [TextSpan(text: ' $name')],
              ),
            ),
            Text.rich(
              TextSpan(
                text: l10n.settingsTitle,
                children: const [WidgetSpan(child: Text(name))],
              ),
            ),
          ],
        ),
      );
      expectHidden(tester, find.byType(RichText));
    });

    testWidgets('of a page\'s title shows, and of a file\'s name there does '
        'not', (tester) async {
      Widget bar({required bool titleIsName}) => QPageAppBar(
        client: FakeFlipperClient(),
        title: l10n.settingsTitle,
        titleIsName: titleIsName,
        showDeviceStatus: false,
      );
      await _pump(tester, bar(titleIsName: false));
      expectShown(tester, find.text(l10n.settingsTitle));
      await _pump(tester, bar(titleIsName: true));
      expectHidden(tester, find.text(l10n.settingsTitle));
    });

    testWidgets('of a release\'s notes shows, and of a catalog app\'s does '
        'not', (tester) async {
      final html = buildChangelogHtml('Fixed the **thing** nobody saw');
      await _pump(tester, ReleaseNotes(html: html));
      await tester.pumpAndSettle();
      expectShown(tester, find.byType(RichText));
      await _pump(tester, ChangelogRenderer(html: html));
      await tester.pumpAndSettle();
      expectHidden(tester, find.byType(RichText));
    });
  });

  group('hex', () {
    testWidgets('cells and the pad, whose pressed key lights up', (
      tester,
    ) async {
      final controller = HexInputController(12, area: '[Test]');
      addTearDown(controller.dispose);
      await _pump(
        tester,
        Column(
          children: [
            HexCellsView(controller: controller, label: 'Hex'),
            HexPad(controller: controller),
          ],
        ),
      );
      expectHidden(tester, find.byType(HexCellsView));
      expectHidden(tester, find.byType(HexPad));
    });

    testWidgets('slots, and the editor\'s inspector and pad', (tester) async {
      final focus = FocusNode();
      addTearDown(focus.dispose);
      final document = HexDocument(Uint8List.fromList([1, 2, 3, 4]));
      addTearDown(document.dispose);
      await _pump(
        tester,
        Column(
          children: [
            const HexSlots(digits: '04A1', bytes: 4),
            Expanded(child: HexInspector(document: document)),
            HexKeypad(document: document, digitFocus: focus, onClose: () {}),
          ],
        ),
      );
      expectHidden(tester, find.byType(HexSlots));
      expectHidden(tester, find.byType(HexInspector));
      expectHidden(tester, find.byType(HexKeypad));
    });
  });
}
