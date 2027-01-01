// Korean on a button is drawn by a second font, and the two have to fit.
//
// Born2bSportyV3 has no Korean, so `kPixelTextStyle` falls back to a cut of
// Galmuri11 Bold that `font/korean.py` refits to it. Nothing fails when the fit
// is wrong: the pixels come out a third too large, or a label sits too high, or
// a letter touches the syllable after it, and a test that only finds the text
// passes all the same.
//
// So this lays text out with the real files, in the style `ProgressButton` has,
// and measures it. It loads them itself, so it cannot tell whether pubspec.yaml
// declares them; `test/font_glyph_coverage_test.dart` does that.
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/pixel_font.dart';
import 'package:qunleashed/components/progress_button.dart';

/// How large one pixel of the fonts is drawn here. Both have 16 to the em.
const int _pixel = 4;

TextPainter _layOut(String text) => TextPainter(
  text: TextSpan(
    text: text,
    style: ProgressButton.defaultTextStyle.copyWith(fontSize: 16.0 * _pixel),
  ),
  textDirection: TextDirection.ltr,
)..layout();

/// The columns and the rows of [text] that have ink in them, in font pixels.
Future<(Set<int>, Set<int>)> _ink(String text) async {
  final painter = _layOut(text);
  final recorder = ui.PictureRecorder();
  // The line has a gap above it that is no whole number of pixels, so the
  // baseline is put on the edge of the twelfth row by hand.
  final baseline = painter.computeDistanceToActualBaseline(
    TextBaseline.alphabetic,
  );
  painter.paint(Canvas(recorder), Offset(0, 12 * _pixel - baseline));
  final width = painter.width.ceil();
  final image = await recorder.endRecording().toImage(width, 16 * _pixel);
  final rgba = (await image.toByteData())!;
  final columns = <int>{};
  final rows = <int>{};
  for (var i = 3; i < rgba.lengthInBytes; i += 4) {
    if (rgba.getUint8(i) < 128) continue;
    columns.add(i ~/ 4 % width ~/ _pixel);
    rows.add(i ~/ 4 ~/ width ~/ _pixel);
  }
  return (columns, rows);
}

Future<void> _load(String family, String path) =>
    (FontLoader(family)..addFont(
          Future.value(ByteData.sublistView(File(path).readAsBytesSync())),
        ))
        .load();

void main() {
  setUpAll(() async {
    await _load(
      kPixelTextStyle.fontFamily!,
      'assets/font/born2b-sporty-v3.ttf',
    );
    await _load('Galmuri11BoldKorean', 'assets/font/galmuri11-bold-korean.ttf');
  });

  test('a Korean label is in two fonts with pixels of one size', () {
    // 12 for a syllable, which would be 16 with the em as Galmuri has it. From
    // our own font 5 for the space, 8 and 7 for the digits, 9 for the sign.
    expect(_layOut('다운로드 45%').width, (4 * 12 + 29) * _pixel);
  });

  test('a letter does not touch the syllable after it', () async {
    // Ours keep the gap on the left and Galmuri's on the right, so without the
    // shift in `font/korean.py` there is none where they meet.
    final gap = _layOut('B').width ~/ _pixel;
    final (columns, _) = await _ink('B로');
    expect(columns, containsAll([gap - 1, gap + 1]));
    expect(columns, isNot(contains(gap)));
  });

  test('a Korean label is centred on the capitals beside it', () async {
    final (_, korean) = await _ink('설');
    final (_, latin) = await _ink('H');
    expect(
      korean.reduce(min) + korean.reduce(max),
      latin.reduce(min) + latin.reduce(max),
    );
  });

  test('a label is as high in Korean as in any other language', () {
    // A button centres its label by this box, so a different one would put
    // Korean higher or lower than the rest.
    final korean = _layOut('설치');
    final latin = _layOut('INSTALL');
    expect(korean.width, 2 * 12 * _pixel, reason: 'not in the Korean font');
    expect(korean.height, latin.height);
    expect(
      korean.computeDistanceToActualBaseline(TextBaseline.alphabetic),
      latin.computeDistanceToActualBaseline(TextBaseline.alphabetic),
    );
  });
}
