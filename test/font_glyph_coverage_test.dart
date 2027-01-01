// Every character the UI can print in the pixel font has a glyph with ink in it.
//
// Born2bSportyV3 is the face on every `ProgressButton` and a few other places.
// It is a pixel font, and a pixel font covers whatever its author drew and
// nothing else. When a string reaches it with a character it has not got,
// Flutter does not fail and does not warn: it substitutes the system face for
// that one character and renders the rest in the pixel font. The result is a
// button that reads `НЕМА З'ЄДНАННЯ` with a serif Є sitting in the middle of
// it, which is how this was found - on a screenshot, months after it shipped.
//
// That is the whole reason this file exists. Nothing else in the toolchain can
// see it. `flutter analyze` has no opinion about glyphs, a widget test renders
// in Flutter's test font unless it loads one itself, and the fallback is by
// design, so there is no error to assert on. The only moment the problem is
// visible is when a human reads a screenshot in a language they speak.
//
// Five things are checked, and `test/korean_pixel_font_test.dart` checks how the
// two fonts fit together in one label:
//
//  1. The fonts the app asks for are the fonts this file validates. `fontFamily`
//     is a string the compiler never checks, and a family Flutter cannot
//     resolve falls back silently and wholesale - a worse version of the same
//     bug, the whole label rather than one character. Nothing but
//     `kPixelTextStyle` may name the first one, because that style carries the
//     second.
//  2. The committed .ttf still maps what `font/src` says it maps. The font is
//     built from that text, and `python font/build.py --check` in CI is what
//     proves the bytes; this is the part of it a Dart test can see.
//  3. The letters this face exists to provide are mapped AND have an outline.
//     Mapped-but-blank is worse than missing: a missing glyph gets the system
//     face, a blank one gets nothing at all.
//  4. Every character of every ARB file - and of its uppercasing, since
//     `firmware_update_button.dart` uppercases its labels - is in the font or
//     in its Korean companion, unless a script in `kFallbackAllowed` names it.
//  5. The licence of the Korean font is listed in pubspec.yaml, which is what
//     puts its text into the builds.
//
// Check 4 is a denylist on purpose. It was an allowlist of claimed ranges
// first, which reads the same way round and is not: a codepoint nobody had
// thought of was skipped in silence, so `№`, `₴` and `ʼ` - all absent from the
// font then, all plausible in a Ukrainian or Russian string - would have
// shipped the original bug with this file green. Now anything unlisted fails,
// and the exemption has to be argued for in a diff.
//
// What it still cannot see, and what covers each instead:
//
//  * Whether a glyph is any good. The shipped solidus was present the whole
//    time and drawn as a zig-zag. Nothing automated can see that; what makes
//    it reviewable is that the shapes are text in `font/src`, so a redraw is
//    a readable diff rather than a change of 55 KB of binary.
//  * Strings that are not in an ARB file. `recover_page.dart` puts a literal
//    `'…'` on a `ProgressButton`, and a label that showed a Flipper filename or
//    a device name could hold any codepoint at all. That is what the platform
//    faces at the end of `kPixelTextStyle`'s fallbacks are for.
//  * The third bundled face, GravityBold8, which has no Cyrillic. Every string
//    set in it is a hardcoded English word.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/pixel_font.dart';
import 'package:qunleashed/services/localization/capitals.dart';

import 'source_files.dart';

/// `fontFamily: 'Something'`. A regex rather than the analyzer, unlike the
/// budget ratchets: the thing being checked is a string literal, so parsing
/// buys no precision, and the AST node for a named argument has already been
/// renamed once between analyzer versions.
final RegExp _fontFamilyLiteral = RegExp("""fontFamily:\\s*['"]([^'"]+)['"]""");

final String kFamily = kPixelTextStyle.fontFamily!;
const String kFontPath = 'assets/font/born2b-sporty-v3.ttf';
const String kKoreanFontPath = 'assets/font/galmuri11-bold-korean.ttf';
const String kSourcePath = 'font/src/born2b-sporty-v3.pixelfont';

/// Scripts the pixel fonts deliberately do not cover, so a character in one
/// falls back to a platform face rather than failing this file.
///
/// Han alone is 20,992 codepoints; nobody is drawing those on a six by nine
/// grid. No ARB file uses any of these today. A script leaves the list by being
/// drawn, or by getting a font of its own as Korean did.
const List<(int, int, String)> kFallbackAllowed = [
  (0x3000, 0x303F, 'CJK punctuation'),
  (0x3040, 0x30FF, 'kana'),
  (0x3400, 0x4DBF, 'Han extension A'),
  (0x4E00, 0x9FFF, 'Han'),
  (0xF900, 0xFAFF, 'Han compatibility'),
  (0xFF00, 0xFFEF, 'full-width punctuation, which Chinese uses'),
  (0x0590, 0x05FF, 'Hebrew'),
  (0x0600, 0x06FF, 'Arabic'),
  (0x0900, 0x097F, 'Devanagari'),
  (0x0E00, 0x0E7F, 'Thai'),
];

/// Codepoints with no ink by definition. A blank glyph is a defect everywhere
/// else, so these are named rather than inferred.
const Set<int> kBlankByDesign = {0x0020, 0x00A0, 0x202F};

/// The letters this face exists to provide, as characters rather than numbers
/// so a reader can see what is at stake.
///
/// Written out here rather than read from the font source, which would be
/// circular: the test would agree with whatever the source said, including a
/// source that had lost them. Ukrainian is why the font was forked; the rest
/// came with it. Nothing but this list keeps a letter that no ARB happens to
/// use today - `Ґ` is one - from quietly disappearing.
const Map<String, String> kMustBeDrawn = {
  'Ukrainian': 'ЄєІіЇїҐґ',
  'Belarusian': 'Ўў',
  'Macedonian': 'ЅѕЃѓЌќ',
  'Macedonian and Bulgarian': 'ЀѐЍѝ',
  'Romanian': 'ȘșȚț',
  'German': 'ẞ',
  'Turkish': 'İıŞşĞğ',
  'punctuation': '–—…•→−✓“”‘’ʼ„‚№\u2011',
};

void main() {
  late final _Font font;
  late final _Font korean;

  setUpAll(() {
    _Font read(String path) {
      final file = File(path);
      expect(file.existsSync(), isTrue, reason: '$path is missing');
      return _Font.parse(file.readAsBytesSync());
    }

    font = read(kFontPath);
    korean = read(kKoreanFontPath);
    // A cmap this small would mean the parser found something it did not
    // understand and reported almost nothing, which would make every
    // assertion below pass by asking nothing.
    expect(
      font.cmap.length,
      greaterThan(400),
      reason:
          'only ${font.cmap.length} codepoints parsed out of $kFontPath; '
          'the parser is reading the wrong thing',
    );
  });

  test('the app asks for the fonts this file validates', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    // The Korean font has to be the first fallback: a platform face ahead of it
    // would print the Korean labels, and the check of the ARB files below would
    // not notice.
    for (final (family, path) in [
      (kFamily, kFontPath),
      (kPixelTextStyle.fontFamilyFallback!.first, kKoreanFontPath),
    ]) {
      expect(
        pubspec,
        matches(
          '- family: ${RegExp.escape(family)}\\n'
          r'\s*fonts:\n\s*- asset: '
          '${RegExp.escape(path)}\\n',
        ),
        reason:
            'pubspec.yaml does not declare $family as $path, so this file is '
            'validating a font the app does not load',
      );
    }

    final declared = RegExp(
      r'^\s*- family: (\S+)',
      multiLine: true,
    ).allMatches(pubspec).map((m) => m.group(1)!).toSet();
    // Families Flutter resolves itself; everything else must be in pubspec.
    const platformFamilies = {'monospace', 'serif', 'sans-serif'};

    final unknown = <String>[];
    final bare = <String>[];
    var seen = 0;
    for (final path in dartFilesUnderLib()) {
      for (final match in _fontFamilyLiteral.allMatches(
        File(path).readAsStringSync(),
      )) {
        seen++;
        final family = match.group(1)!;
        if (family == kFamily && !path.endsWith('components/pixel_font.dart')) {
          bare.add(path);
        }
        if (declared.contains(family) || platformFamilies.contains(family)) {
          continue;
        }
        unknown.add('$path: $family');
      }
    }
    expect(
      seen,
      greaterThan(0),
      reason:
          'no fontFamily literal was found anywhere under lib/, so this '
          'check examined nothing',
    );
    expect(
      unknown,
      isEmpty,
      reason:
          'These fontFamily values are not declared in pubspec.yaml. '
          'Flutter does not fail on an unresolvable family - it silently '
          'renders the whole string in the default face.\n'
          '${unknown.join('\n')}',
    );
    expect(
      bare,
      isEmpty,
      reason:
          'these name the pixel font by itself, which leaves Korean to the '
          'platform; start from kPixelTextStyle',
    );
  });

  test('the licence of the Korean font goes into every build', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      matches(r'\n  licenses:\n    - assets/font/galmuri11-OFL\.txt\n'),
      reason: 'the licence asks for its text in every copy of the font',
    );
    expect(File('assets/font/galmuri11-OFL.txt').existsSync(), isTrue);
  });

  test('the committed font is the one the source describes', () {
    final source = File(kSourcePath);
    expect(
      source.existsSync(),
      isTrue,
      reason: '$kSourcePath is missing; $kFontPath is built from it',
    );
    final mapped = RegExp(r'^map ([0-9A-F]{4}) ', multiLine: true)
        .allMatches(source.readAsStringSync())
        .map((m) => int.parse(m.group(1)!, radix: 16))
        .toSet();
    expect(
      mapped.length,
      greaterThan(400),
      reason:
          'found only ${mapped.length} map lines in $kSourcePath; the '
          'format has changed and this check is reading nothing',
    );
    // `python font/build.py --check` is what proves the bytes match, and CI
    // runs it. This is the part of that a Dart test can see: a .ttf edited by
    // hand, or left behind by a source change, stops agreeing here.
    expect(
      mapped.difference(font.cmap.keys.toSet()).map(_name).toList()..sort(),
      isEmpty,
      reason:
          'the source maps codepoints the committed font has not got. '
          'Rebuild it with `python font/build.py`.',
    );
    expect(
      font.cmap.keys.toSet().difference(mapped).map(_name).toList()..sort(),
      isEmpty,
      reason:
          'the committed font maps codepoints the source does not. '
          'Rebuild it with `python font/build.py`.',
    );
  });

  test('the letters this face exists to provide are drawn', () {
    final missing = <String>[];
    final blank = <String>[];
    for (final MapEntry(key: language, value: characters)
        in kMustBeDrawn.entries) {
      for (final character in characters.runes) {
        final glyph = font.cmap[character];
        if (glyph == null) {
          missing.add('$language ${_name(character)}');
        } else if (!font.hasInk(glyph)) {
          blank.add('$language ${_name(character)}');
        }
      }
    }
    expect(
      missing,
      isEmpty,
      reason:
          '$kFamily lost glyphs it is supposed to have. Rebuild it with '
          '`python font/build.py` rather than editing the .ttf.',
    );
    expect(
      blank,
      isEmpty,
      reason:
          'These codepoints are mapped to a glyph with no outline, which '
          'renders as nothing at all - worse than the fallback this font '
          'exists to remove, because there is no fallback for a glyph that '
          'is present and empty.',
    );
  });

  // No translation has one yet: the first Chinese string with a comma would.
  test('Chinese punctuation is left to the platform', () {
    expect('，。：；？！（）「」、'.runes.where((c) => !_fallbackAllowed(c)), isEmpty);
  });

  test('every translated string is printable in the button font', () {
    final arbFiles = Directory('translations')
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.arb'))
        .toList();
    // Without this the whole test is a no-op the moment the ARB files move or
    // get renamed, and a no-op that reports success is how a guard becomes
    // decoration. `test/translation_completeness_test.dart` guards itself the
    // same way, for the same reason.
    expect(
      arbFiles.length,
      greaterThanOrEqualTo(2),
      reason:
          'found ${arbFiles.length} .arb files under translations/; '
          'this test cannot check anything without them',
    );

    final offenders = <String, List<String>>{};
    final examined = <int>{};
    for (final file in arbFiles) {
      final strings =
          jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      for (final MapEntry(key: key, value: value) in strings.entries) {
        if (key.startsWith('@') || value is! String) continue;
        // The firmware button renders its label in capitals, so they are as
        // much a rendered string as the stored one.
        final capitals = capitalsIn('${strings['@@locale']}', value);
        for (final character in '$value$capitals'.runes) {
          if (_isWhitespaceOrControl(character)) continue;
          if (_fallbackAllowed(character)) continue;
          examined.add(character);
          final glyph = font.cmap[character];
          if (glyph != null && font.hasInk(glyph)) continue;
          final koreanGlyph = korean.cmap[character];
          if (koreanGlyph != null && korean.hasInk(koreanGlyph)) continue;
          if (glyph != null && kBlankByDesign.contains(character)) continue;
          offenders
              .putIfAbsent(_name(character), () => <String>[])
              .add('${file.uri.pathSegments.last}:$key');
        }
      }
    }

    expect(
      examined.length,
      greaterThan(100),
      reason:
          'only ${examined.length} distinct codepoints were examined; '
          'the ARB files read as near-empty, so this test proved nothing',
    );
    expect(
      examined.any((c) => c >= 0x0400 && c <= 0x04FF),
      isTrue,
      reason:
          'no Cyrillic was examined at all, so the locale this font was '
          'fixed for is not being checked',
    );
    expect(
      examined.any((c) => c >= 0xAC00 && c <= 0xD7A3),
      isTrue,
      reason: 'no Korean was examined, so its font is not being checked',
    );
    expect(
      offenders,
      isEmpty,
      reason:
          'These characters have no glyph with ink in the pixel fonts, so a '
          'label containing one renders that character in the system face '
          'and the rest in the pixel face. Draw them in $kSourcePath and '
          'rebuild, or add the script to kFallbackAllowed with a reason. A '
          'Korean one goes into the set font/korean.py builds from.\n'
          '${offenders.entries.map((e) => '  ${e.key}: ${e.value.take(3).join(', ')}').join('\n')}',
    );
  });
}

String _name(int codepoint) =>
    'U+${codepoint.toRadixString(16).toUpperCase().padLeft(4, '0')} '
    '${String.fromCharCode(codepoint)}';

/// The label in [kFallbackAllowed] is documentation for the reader of that
/// table, not something a caller needs; this only answers whether the
/// codepoint is in one of those scripts.
bool _fallbackAllowed(int codepoint) => kFallbackAllowed.any(
  (range) => codepoint >= range.$1 && codepoint <= range.$2,
);

bool _isWhitespaceOrControl(int codepoint) =>
    codepoint < 0x20 ||
    codepoint == 0x7F ||
    codepoint == 0x200B ||
    codepoint == 0x200E ||
    codepoint == 0x200F ||
    codepoint == 0xFEFF;

/// The parts of a TrueType file this test needs: which codepoints map to which
/// glyph, and which glyphs have an outline.
class _Font {
  _Font(this.cmap, this._inked);

  final Map<int, int> cmap;
  final Set<int> _inked;

  bool hasInk(int glyphId) => _inked.contains(glyphId);

  static _Font parse(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    final tables = <String, int>{};
    final tableCount = data.getUint16(4);
    for (var i = 0; i < tableCount; i++) {
      final record = 12 + i * 16;
      final tag = String.fromCharCodes(
        Uint8List.sublistView(data, record, record + 4),
      );
      tables[tag] = data.getUint32(record + 8);
    }
    return _Font(
      _readCmap(data, _need(tables, 'cmap')),
      _readInkedGlyphs(data, tables),
    );
  }

  static int _need(Map<String, int> tables, String tag) {
    final offset = tables[tag];
    if (offset == null) throw StateError('the font has no $tag table');
    return offset;
  }

  /// Glyph ids whose `loca` entry has a non-zero length. A glyph with a
  /// zero-length entry is blank - which is what an all-paper bitmap produces,
  /// and what nothing else in the toolchain would notice.
  static Set<int> _readInkedGlyphs(ByteData data, Map<String, int> tables) {
    final head = _need(tables, 'head');
    final maxp = _need(tables, 'maxp');
    final loca = _need(tables, 'loca');
    final longFormat = data.getInt16(head + 50) == 1;
    final glyphCount = data.getUint16(maxp + 4);

    int offsetAt(int index) => longFormat
        ? data.getUint32(loca + index * 4)
        : data.getUint16(loca + index * 2) * 2;

    final inked = <int>{};
    for (var glyph = 0; glyph < glyphCount; glyph++) {
      if (offsetAt(glyph + 1) > offsetAt(glyph)) inked.add(glyph);
    }
    return inked;
  }

  /// The codepoint-to-glyph mapping, from the format 4 cmap subtable.
  ///
  /// Both fonts have two subtables, both format 4. Only that format is read,
  /// and an unexpected one throws rather than returning a partial mapping.
  static Map<int, int> _readCmap(ByteData data, int start) {
    final subtableCount = data.getUint16(start + 2);
    var best = -1;
    for (var i = 0; i < subtableCount; i++) {
      final record = start + 4 + i * 8;
      final platform = data.getUint16(record);
      final encoding = data.getUint16(record + 2);
      final offset = start + data.getUint32(record + 4);
      if ((platform == 3 && encoding == 1) ||
          (platform == 0 && encoding == 3)) {
        best = offset;
        if (platform == 3) break;
      }
    }
    if (best < 0) throw StateError('no Unicode cmap subtable');

    final format = data.getUint16(best);
    if (format != 4) throw StateError('cmap subtable is format $format, not 4');
    final end = best + data.getUint16(best + 2);

    final segments = data.getUint16(best + 6) ~/ 2;
    final endCodes = best + 14;
    final startCodes = endCodes + segments * 2 + 2;
    final deltas = startCodes + segments * 2;
    final rangeOffsets = deltas + segments * 2;

    final mapping = <int, int>{};
    for (var segment = 0; segment < segments; segment++) {
      final last = data.getUint16(endCodes + segment * 2);
      final first = data.getUint16(startCodes + segment * 2);
      if (first > last) continue;
      final delta = data.getInt16(deltas + segment * 2);
      final rangeOffsetAt = rangeOffsets + segment * 2;
      final rangeOffset = data.getUint16(rangeOffsetAt);

      for (var code = first; code <= last && code != 0xFFFF; code++) {
        final int glyph;
        if (rangeOffset == 0) {
          glyph = (code + delta) & 0xFFFF;
        } else {
          final at = rangeOffsetAt + rangeOffset + (code - first) * 2;
          // Bounded by the subtable, not the file: a read past the subtable
          // would return whatever the next table holds and report codepoints
          // as covered that are not.
          if (at + 1 >= end || at + 1 >= data.lengthInBytes) {
            throw StateError('cmap subtable is truncated at offset $at');
          }
          final raw = data.getUint16(at);
          glyph = raw == 0 ? 0 : (raw + delta) & 0xFFFF;
        }
        if (glyph != 0) mapping[code] = glyph;
      }
    }
    return mapping;
  }
}
