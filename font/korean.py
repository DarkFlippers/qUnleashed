#!/usr/bin/env python3
"""Build the Korean companion of Born2bSportyV3 out of Galmuri11 Bold.

Born2bSportyV3 has no Korean, and 11,172 syllables are not going to be drawn
here. Galmuri11 Bold has them all, in strokes that are two pixels thick like
ours except where a syllable is crowded, so the app falls back to it. Four
things are changed on the way:

  * It is cut down to the 2,350 syllables of KS X 1001, the set Korean text is
    written with, and the 51 letters they are made of: 0.3 MB instead of 2.6.
  * One of its pixels becomes one of ours. It has 12 to the em and Born2bSportyV3
    has 16, so at the same font size its pixels would be a third larger.
  * It stands on our lines: the same ascender, descender and line gap, so a
    button is laid out alike in both, and a pixel lower, so that both are centred
    alike.
  * It moves a pixel right. Our letters keep the gap to their neighbour on the
    left and Galmuri's on the right, so in `USB로` the B would touch the 로.

    python font/korean.py                     # download Galmuri and build
    python font/korean.py --galmuri x.ttf     # build from a file already here

Needs `pip install fonttools`. Run from the repository root. CI does not run
this, because it would download Galmuri on every pull request;
`test/font_glyph_coverage_test.dart` checks what the result can print and
`test/korean_pixel_font_test.dart` how it fits.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import sys
import urllib.request
import zipfile
from pathlib import Path

from fontTools import subset
from fontTools.ttLib import TTFont
from fontTools.ttLib.scaleUpem import scale_upem

from build import OUTPUT as LATIN, PX

RELEASE = (
    "https://github.com/quiple/galmuri/releases/download/v2.40.4/"
    "Galmuri-v2.40.4.zip"
)
MEMBER = "Galmuri11-Bold.ttf"
SHA256 = "45d901e379138dd91873af157640f60aa4cf6beaa885c3efd2a8c279e039a237"
OUTPUT = Path("assets/font/galmuri11-bold-korean.ttf")

GALMURI_PX = 100  # one of its pixels, in its units: 1200, and 12 pixels, to the em
PIXELS_PER_EM = 16  # in Born2bSportyV3
RIGHT, DOWN = 1, 1  # pixels; its syllables are 11 high and our capitals 9

# KS X 1001 keeps its syllables in rows B0 to C8 of EUC-KR, 94 to a row.
SYLLABLES = [
    ord(bytes([row, cell]).decode("euc_kr"))
    for row in range(0xB0, 0xC9)
    for cell in range(0xA1, 0xFF)
]
LETTERS = list(range(0x3131, 0x3164))


def read_galmuri(path: Path | None) -> bytes:
    if path is not None:
        data = path.read_bytes()
    else:
        print(f"downloading {RELEASE}")
        with urllib.request.urlopen(RELEASE, timeout=60) as response:
            archive = zipfile.ZipFile(io.BytesIO(response.read()))
        data = archive.read(MEMBER)
    found = hashlib.sha256(data).hexdigest()
    if found != SHA256:
        raise ValueError(f"this is not the {MEMBER} the build is for: {found}")
    return data


def build(galmuri: bytes, latin: TTFont) -> TTFont:
    font = TTFont(io.BytesIO(galmuri), recalcTimestamp=False)
    options = subset.Options()
    options.drop_tables += ["GPOS", "GSUB"]
    options.ignore_missing_unicodes = False
    options.name_IDs = ["*"]
    options.notdef_outline = True
    subsetter = subset.Subsetter(options)
    subsetter.populate(unicodes=SYLLABLES + LETTERS)
    subsetter.subset(font)

    # The em grows and the drawings do not, which is what shrinks a pixel. After
    # that both fonts can count in the same units.
    font["head"].unitsPerEm = PIXELS_PER_EM * GALMURI_PX
    scale_upem(font, latin["head"].unitsPerEm)

    glyf, hmtx = font["glyf"], font["hmtx"]
    for name in font.getGlyphOrder():
        glyph = glyf[name]
        glyph.coordinates.translate((RIGHT * PX, -DOWN * PX))
        glyph.recalcBounds(glyf)
        advance, _ = hmtx[name]
        if glyph.xMin < PX or glyph.xMax > advance:
            raise ValueError(f"{name} would touch the character beside it")
        hmtx[name] = (advance, glyph.xMin)

    for table, fields in {
        "hhea": ("ascent", "descent", "lineGap"),
        "OS/2": ("sTypoAscender", "sTypoDescender", "sTypoLineGap",
                 "usWinAscent", "usWinDescent"),
    }.items():
        for field in fields:
            setattr(font[table], field, getattr(latin[table], field))
    font["head"].macStyle |= 1  # bold, as its OS/2 table already says

    # The English copyright and licence records stay as they are: the licence
    # asks for both in every copy.
    names = font["name"]
    for name_id, value in {
        1: "Galmuri11 Bold Korean",
        3: "qUnleashed:Galmuri11 Bold Korean:2.40.4",
        4: "Galmuri11 Bold Korean",
        6: "Galmuri11-Bold-Korean",
        10: "Galmuri11 Bold 2.40.4 by Lee Minseo, cut down to Korean and refitted "
        "to the pixel size and the lines of Born2bSportyV3 for the qUnleashed "
        "Flipper Zero companion app.",
        16: "Galmuri11 Korean",
        21: "Galmuri11 Korean",
    }.items():
        names.setName(value, name_id, 3, 1, 0x409)
    return font


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--galmuri", type=Path,
                        help=f"{MEMBER} of the pinned release, already here")
    parser.add_argument("--output", type=Path, default=OUTPUT)
    args = parser.parse_args()

    if not LATIN.exists():
        print(f"{LATIN} not found; run this from the repository root", file=sys.stderr)
        return 2
    font = build(read_galmuri(args.galmuri), TTFont(LATIN))
    font.save(args.output)
    built = args.output.read_bytes()
    print(f"wrote {args.output}: {len(built)} bytes, "
          f"md5 {hashlib.md5(built).hexdigest()}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
