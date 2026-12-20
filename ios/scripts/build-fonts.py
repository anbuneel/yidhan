#!/usr/bin/env python3
"""Builds the static faces the iOS app bundles: four Piazzolla, two Commissioner.

The sources are variable fonts in the google/fonts repository.

- Piazzolla, ofl/piazzolla/ (axes: optical size 8 to 30, weight 100 to 900), the
  serif for notes. Each face pins the optical size at 18, as the web build does, and
  one weight: 400 and 600, roman and italic.
- Commissioner, ofl/commissioner/ (axes: weight 100 to 900, slant -12 to 0, flair 0 to
  100, volume 0 to 100), the sans for the interface. Roman only, weights 400 and 600,
  with slant, flair and volume at 0, the plain design upstream ships as its default.

Nothing is subset: the faces keep every script upstream has, Cyrillic and Greek
included.

    python3 -m venv /tmp/fonts-venv && /tmp/fonts-venv/bin/pip install fonttools==4.60.2
    /tmp/fonts-venv/bin/python ios/scripts/build-fonts.py <folder with the three upstream TTFs>

The folder must hold `Piazzolla[opsz,wght].ttf`, `Piazzolla-Italic[opsz,wght].ttf` and
`Commissioner[FLAR,VOLM,slnt,wght].ttf`. Output goes to ios/Yidhan/Fonts/. Copy each
family's upstream OFL.txt there as piazzolla-OFL.txt and commissioner-OFL.txt.

The Piazzolla files in the repo were built on 2026-12-19 from google/fonts commit
f9f88c84 (the last to touch ofl/piazzolla); the Commissioner files on 2026-12-20 from
commit 58a6923c (the last to touch ofl/commissioner). SHA-256 of the sources:
    b6b6451daba93a4b71f88ca8e37a66c3fd2b4e57ec54a407cddf6ae65b62c7b7  Piazzolla[opsz,wght].ttf
    ffeb38d0c9b332f6ef685352bfbae5e65775ccdc2ae142f49ac8ed2d7d215268  Piazzolla-Italic[opsz,wght].ttf
    866b403dd8ab4168858e1e8fca6485eea5c3ea7b99f7342039d083f28d561912  Commissioner[FLAR,VOLM,slnt,wght].ttf

The script prints each face's PostScript name. Those names are what the app asks iOS
for (`AppFonts.swift`); `ios/scripts/check-fonts.swift` fails the build if they drift.
"""

import sys
from pathlib import Path

from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

OPTICAL_SIZE = 18
OUT = Path(__file__).resolve().parent.parent / "Yidhan" / "Fonts"

# (source file, weight, the other axes to pin, output file)
PIAZZOLLA = {"opsz": OPTICAL_SIZE}
COMMISSIONER = {"slnt": 0, "FLAR": 0, "VOLM": 0}
FACES = [
    ("Piazzolla[opsz,wght].ttf", 400, PIAZZOLLA, "Piazzolla-Regular.ttf"),
    ("Piazzolla[opsz,wght].ttf", 600, PIAZZOLLA, "Piazzolla-SemiBold.ttf"),
    ("Piazzolla-Italic[opsz,wght].ttf", 400, PIAZZOLLA, "Piazzolla-Italic.ttf"),
    ("Piazzolla-Italic[opsz,wght].ttf", 600, PIAZZOLLA, "Piazzolla-SemiBoldItalic.ttf"),
    ("Commissioner[FLAR,VOLM,slnt,wght].ttf", 400, COMMISSIONER, "Commissioner-Regular.ttf"),
    ("Commissioner[FLAR,VOLM,slnt,wght].ttf", 600, COMMISSIONER, "Commissioner-SemiBold.ttf"),
]


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    source = Path(sys.argv[1])
    for file, weight, others, out in FACES:
        font = TTFont(source / file)
        # Two passes. Piazzolla's STAT table names optical sizes 8, 14 and 30 only, so
        # `updateFontNames=True` refuses to pin 18. The weight is pinned first, with the
        # names updated from it; the other axes are pinned second and leave the names
        # alone, so no face carries a size or a slant in its name. Commissioner's other
        # axes are pinned at their defaults, which name nothing either way.
        named = instantiateVariableFont(font, {"wght": weight}, updateFontNames=True)
        static = instantiateVariableFont(named, others)
        static.save(OUT / out)
        names = static["name"]
        print(
            f"{out}: PostScript {names.getDebugName(6)!r}, family {names.getDebugName(1)!r}, "
            f"style {names.getDebugName(2)!r}, typographic {names.getDebugName(16)!r} / "
            f"{names.getDebugName(17)!r}, {len(static.getBestCmap())} code points"
        )


if __name__ == "__main__":
    main()
