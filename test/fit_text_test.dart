// The app's own words are whole in every language, in the places that are
// narrow: one line gets smaller instead of losing its end, and a text that
// wraps gets smaller instead of breaking in the middle of a word. #740.
//
// `flutter_test` draws every letter as a square of the font size, so a text of
// ten letters at 10 is 100 wide here.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/fit_text.dart';

const _style = TextStyle(fontSize: 10, height: 1);

Widget _line(String text, {AlignmentGeometry? alignment}) => alignment == null
    ? FitText.line(child: Text(text, style: _style))
    : FitText.line(
        alignment: alignment,
        child: Text(text, style: _style),
      );

Widget _words(String text) => FitText.words(child: Text(text, style: _style));

Future<void> _pump(WidgetTester tester, Widget child, {double? width}) =>
    tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, child: child),
        ),
      ),
    );

RenderFitText _fit(WidgetTester tester) =>
    tester.renderObject(find.byType(FitText));

int _lines(WidgetTester tester) =>
    tester.renderObject<RenderParagraph>(find.byType(RichText)).size.height ~/
    10;

void main() {
  testWidgets('a line that fits is left alone', (tester) async {
    await _pump(tester, _line('ten letter'), width: 120);
    expect(_fit(tester).scale, 1);
    expect(tester.getRect(find.byType(RichText)).width, 100);
  });

  testWidgets('a line that does not fit gets smaller', (tester) async {
    await _pump(tester, _line('ten letter'), width: 50);
    expect(_fit(tester).scale, .5);
    expect(_lines(tester), 1);
    // Where it is drawn, and how much room it takes.
    expect(
      tester.getRect(find.byType(RichText)),
      const Rect.fromLTWH(0, 0, 50, 5),
    );
    expect(tester.getSize(find.byType(FitText)), const Size(50, 5));
  });

  testWidgets('a line with a floor is cut below it', (tester) async {
    Future<(double, bool)> at(double width) async {
      await _pump(
        tester,
        const FitText.line(
          minScale: .6,
          child: Text(
            'ten letter',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _style,
          ),
        ),
        width: width,
      );
      final text = tester.renderObject<RenderParagraph>(find.byType(RichText));
      return (_fit(tester).scale, text.didExceedMaxLines);
    }

    expect(await at(70), (.7, false));
    expect(await at(30), (.6, true));
    expect(tester.getSize(find.byType(FitText)), const Size(30, 6));
  });

  testWidgets('a tap reaches what is drawn under it', (tester) async {
    final taps = <String>[];
    await _pump(
      tester,
      FitText.line(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final half in const ['left1', 'right'])
              GestureDetector(
                onTap: () => taps.add(half),
                child: Text(half, style: _style),
              ),
          ],
        ),
      ),
      width: 50,
    );
    // Half the size, so this is the second one, at 60 of its 100.
    await tester.tapAt(const Offset(30, 2));
    expect(taps, ['right']);
  });

  testWidgets('a text wraps before it gets smaller', (tester) async {
    await _pump(tester, _words('two words'), width: 50);
    expect(_fit(tester).scale, 1);
    expect(_lines(tester), 2);
  });

  testWidgets('a word is not broken', (tester) async {
    await _pump(tester, _words('a longestword'), width: 55);
    expect(_fit(tester).scale, .5);
    expect(_lines(tester), 2);
    expect(tester.getSize(find.byType(FitText)).height, 10);
  });

  testWidgets('the text stands where it is told to', (tester) async {
    Future<double> left(AlignmentGeometry? alignment) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 100,
              height: 10,
              child: _line('four', alignment: alignment),
            ),
          ),
        ),
      );
      return tester.getTopLeft(find.byType(RichText)).dx -
          tester.getTopLeft(find.byType(FitText)).dx;
    }

    expect(await left(null), 0);
    expect(await left(Alignment.center), 30);
  });

  testWidgets('it works where sizes are asked for first', (tester) async {
    // An `IntrinsicHeight` and a dialog ask before they lay out, which a
    // `LayoutBuilder` cannot answer.
    for (final child in [_line('ten letter'), _words('longestwor')]) {
      await _pump(tester, IntrinsicHeight(child: child), width: 50);
      expect(tester.getSize(find.byType(FitText)), const Size(50, 5));
      expect(
        _fit(tester).getDryLayout(const BoxConstraints(maxWidth: 50)),
        const Size(50, 5),
      );
    }
  });

  testWidgets('beside other text it stands on the same line', (tester) async {
    await _pump(
      tester,
      Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          SizedBox(width: 50, child: _line('ten letter')),
          const Text('x', style: _style),
        ],
      ),
    );
    final texts = find.byType(RichText);
    // The letters here reach three quarters of the size above the line.
    expect(tester.getRect(texts.first).top, closeTo(3.75, .01));
    expect(tester.getRect(texts.last).top, 0);
  });

  testWidgets('a label column grows with the text, up to half', (tester) async {
    for (final (scaler, width) in [
      (const TextScaler.linear(.8), 100.0),
      (const TextScaler.linear(1.3), 130.0),
      (const TextScaler.linear(2), 150.0),
      (const _SmallOnly(), 130.0),
    ]) {
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(textScaler: scaler),
          child: Builder(
            builder: (context) =>
                SizedBox(width: labelColumnWidth(context, 100, fontSize: 11)),
          ),
        ),
      );
      expect(
        tester.widget<SizedBox>(find.byType(SizedBox)).width,
        closeTo(width, .01),
      );
    }
  });
}

/// As Android 14 does it: small text gets larger, and large text hardly.
class _SmallOnly extends TextScaler {
  const _SmallOnly();

  @override
  double scale(double fontSize) => fontSize < 20 ? fontSize * 1.3 : fontSize;

  @override
  double get textScaleFactor => 1.3;
}
