/// The pixel face, named once.
///
/// A `fontFamily` is a string nothing checks. A family Flutter cannot resolve
/// is not an error: it falls back to the platform face for the whole string,
/// silently, which is a louder version of the bug this font was forked to fix.
library;

import 'package:flutter/painting.dart';

/// Text in the pixel face. Give it a size and a color with `copyWith`.
///
/// It is a style rather than a family name so that nobody can take the face
/// without what stands in for it. Forgetting that looks right in every language
/// but Korean.
///
/// A Korean label takes its syllables from the first fallback, which holds
/// Korean and nothing else, and its spaces, digits and Latin from the family.
/// `font/korean.py` fits the two together, so a label that mixes them has
/// pixels of one size on one line.
///
/// `test/font_glyph_coverage_test.dart` keeps every translated string
/// printable in those two, apart from the scripts it exempts. The platform's
/// faces are here for those scripts, and for a label that would show a name
/// from a Flipper, which can carry any codepoint. Without a face to fall back
/// to, such a character resolves against whatever the platform picks first,
/// which on some platforms is nothing.
const TextStyle kPixelTextStyle = TextStyle(
  fontFamily: 'Born2bSportyV3',
  fontFamilyFallback: ['Galmuri11BoldKorean', 'Roboto', 'Arial', 'sans-serif'],
);
