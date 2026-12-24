// The picture above ADR 0013 §1's question: where things are at each moment,
// and that the moments are really drawn.
import 'dart:async' show FutureOr;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/option/widgets/ladybird_scene.dart';

import 'kept_lines.dart';

Duration ms(int value) => Duration(milliseconds: value);

void main() {
  group('while the question is open', () {
    test('the ladybird walks in place and the city goes past it', () {
      final frames = [
        for (var i = 0; i < 8; i++) ladybirdFrameAt(walked: ms(90 * i)),
      ];

      expect([for (final f in frames) f.bug!.cell], [0, 1, 2, 3, 4, 5, 6, 7]);
      expect({for (final f in frames) (f.bug!.x, f.bug!.y)}, {(22, 8)});
      expect([for (final f in frames) f.near], [0, 2, 4, 6, 8, 10, 12, 14]);
      // A quarter of the speed, which is what makes it look further away.
      expect([for (final f in frames) f.far], [0, 0, 1, 1, 2, 2, 3, 3]);
      expect(frames.map((f) => f.jar), everyElement(isNull));
    });

    test('nothing changes between two steps, so nothing is drawn', () {
      expect(ladybirdFrameAt(walked: ms(90)), ladybirdFrameAt(walked: ms(179)));
    });

    test('and both layers come round without a gap', () {
      // The picture is drawn twice, a width apart, so an offset has to stay
      // inside one width whatever the hour.
      for (var i = 0; i < 2000; i++) {
        final frame = ladybirdFrameAt(walked: ms(90 * i));
        expect(frame.near, inInclusiveRange(0, 127));
        expect(frame.far, inInclusiveRange(0, 255));
      }
    });
  });

  group('Allow', () {
    LadybirdFrame at(int since) =>
        ladybirdFrameAt(walked: ms(900), answer: true, sinceAnswer: ms(since));

    test('drops the jar from above the scene onto the ladybird', () {
      expect(at(0).jar!.y, -62);
      expect(at(200).jar!.y, inExclusiveRange(-62, 2));
      expect(at(380).jar, (x: 18, y: 2));
    });

    test('the jar and the ladybird shake together, and settle', () {
      final shaking = [for (var t = 390; t < 900; t += 10) at(t)];
      expect(
        {for (final f in shaking) f.jar!.x - f.bug!.x},
        {-4},
        reason: 'the ladybird stays where it is inside the jar',
      );
      expect({for (final f in shaking) f.jar!.x}, hasLength(greaterThan(1)));

      final settled = at(1800);
      expect(settled.jar, (x: 18, y: 2));
      expect(settled.bug, (cell: 0, x: 22, y: 8));
      expect(at(60000), settled);
    });

    test('stops the city where it was', () {
      expect(at(1800).near, ladybirdFrameAt(walked: ms(900)).near);
      expect(at(1800).far, ladybirdFrameAt(walked: ms(900)).far);
    });
  });

  group("Don't allow", () {
    LadybirdFrame at(int since) => ladybirdFrameAt(
      walked: Duration.zero,
      answer: false,
      sinceAnswer: ms(since),
    );

    test('opens the wings and leaves over the top right corner', () {
      expect([at(0).bug!.cell, at(60).bug!.cell, at(120).bug!.cell], [8, 9, 8]);
      final path = [for (var t = 350; t < 1750; t += 50) at(t).bug!];
      for (final (i, next) in path.indexed.skip(1)) {
        expect(next.x, greaterThanOrEqualTo(path[i - 1].x));
        expect(next.y, lessThan(path[i - 1].y));
      }
      // The sheet's cells are 52 high, so this is off the picture and what
      // follows is not a ladybird vanishing in front of the user.
      expect(path.last.y, lessThan(-52));
      expect(at(1750).bug, isNull);
      expect(at(60000), at(1750));
    });

    test('and never has a jar', () {
      for (var t = 0; t < 2000; t += 50) {
        expect(at(t).jar, isNull);
      }
    });
  });

  group('on screen', () {
    final painted = GlobalKey();

    Future<void> pump(
      WidgetTester tester, {
      bool? answer,
      bool still = false,
    }) => tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(disableAnimations: still),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: RepaintBoundary(
              key: painted,
              child: SizedBox(
                width: kLadybirdWidth.toDouble(),
                child: LadybirdScene(answer: answer),
              ),
            ),
          ),
        ),
      ),
    );

    /// Lets the real files be read and decoded, which a widget test's own clock
    /// never gets to, until [done] says that they were.
    ///
    /// Until, and not for a length of time: `flutter_test` answers for the
    /// files itself, but only up to the case below that takes them away. After
    /// it they come from the engine, in more steps, and CI runs these in any
    /// order.
    Future<void> until(
      WidgetTester tester,
      FutureOr<bool> Function() done,
    ) async {
      for (var i = 0; i < 100 && !await done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
    }

    /// The scene as it is drawn, four bytes to a pixel.
    Future<ByteData> raster(WidgetTester tester) async {
      final boundary =
          painted.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final bytes = await tester.runAsync(() async {
        final image = await boundary.toImage();
        final data = await image.toByteData(
          format: ui.ImageByteFormat.rawStraightRgba,
        );
        image.dispose();
        return data!;
      });
      return bytes!;
    }

    /// How many of the scene's pixels are orange, and how many are black.
    Future<({int orange, int black})> pixels(WidgetTester tester) async {
      final bytes = await raster(tester);
      var orange = 0;
      var black = 0;
      for (var i = 0; i < bytes.lengthInBytes; i += 4) {
        final rgba = bytes.getUint32(i);
        if (rgba == 0xFF8200FF) orange++;
        if (rgba == 0x000000FF) black++;
      }
      return (orange: orange, black: black);
    }

    Future<void> load(WidgetTester tester) =>
        until(tester, () async => (await pixels(tester)).orange > 0);

    testWidgets('is the size of a Flipper screen, in two colours', (
      tester,
    ) async {
      await pump(tester, still: true);
      expect(tester.getSize(find.byType(LadybirdScene)), const Size(128, 64));
      expect((await pixels(tester)).orange, 0, reason: 'nothing loaded yet');

      await load(tester);
      final drawn = await pixels(tester);
      expect(drawn.orange, greaterThan(1000));
      // The corners are rounded, so a few pixels are neither.
      expect(drawn.orange + drawn.black, greaterThan(128 * 64 - 150));
    });

    testWidgets('each answer changes the picture', (tester) async {
      await pump(tester, still: true);
      await load(tester);
      final asked = await pixels(tester);

      await pump(tester, still: true, answer: true);
      final allowed = await pixels(tester);
      await pump(tester, still: true, answer: false);
      final refused = await pixels(tester);

      expect(allowed, isNot(asked), reason: 'the jar is over it');
      expect(refused.orange, lessThan(asked.orange), reason: 'it has gone');
    });

    testWidgets('walks until there is an answer, and then comes to rest', (
      tester,
    ) async {
      await pump(tester);
      await tester.pump(const Duration(seconds: 30));
      expect(tester.hasRunningAnimations, isTrue);

      await pump(tester, answer: true);
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(
        tester.hasRunningAnimations,
        isFalse,
        reason: 'the screen it is left on costs no frames',
      );
    });

    testWidgets('the city stands still once there is an answer', (
      tester,
    ) async {
      await pump(tester);
      await load(tester);
      Future<List<int>> after(int milliseconds) async {
        await tester.pump(ms(milliseconds));
        return (await raster(tester)).buffer.asUint8List();
      }

      expect(await after(180), isNot(await after(180)), reason: 'it was going');

      await pump(tester, answer: true);
      // The jar has settled by 1600 and the scene is still being ticked, so
      // what could differ between these two is the city and nothing else.
      expect(await after(1620), await after(150));
      expect(tester.hasRunningAnimations, isTrue);
    });

    testWidgets('does not move where the system asks for no animations', (
      tester,
    ) async {
      await pump(tester, still: true);
      expect(tester.hasRunningAnimations, isFalse);
      await pump(tester, still: true, answer: false);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('does not play an answer that was already drawn still', (
      tester,
    ) async {
      await pump(tester, still: true, answer: true);
      await pump(tester, answer: true);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('stops where the system starts asking for none', (
      tester,
    ) async {
      await pump(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(tester.hasRunningAnimations, isTrue);
      await pump(tester, still: true);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('says nothing to a screen reader', (tester) async {
      await pump(tester, still: true);
      expect(
        find.descendant(
          of: find.byType(LadybirdScene),
          matching: find.byType(ExcludeSemantics),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a picture that will not load is a black one, and is logged', (
      tester,
    ) async {
      recordKeptLines();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMessageHandler('flutter/assets', (_) async => null);
      addTearDown(
        () => messenger.setMockMessageHandler('flutter/assets', null),
      );
      rootBundle.clear();

      Iterable<String> said() =>
          keptLines.where((l) => l.contains('the picture of the notice'));
      await pump(tester, still: true);
      await until(tester, () => said().isNotEmpty);

      expect(tester.takeException(), isNull);
      expect((await pixels(tester)).orange, 0);
      expect(said(), hasLength(1));
    });
  });
}
