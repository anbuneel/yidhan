#!/usr/bin/env python3
"""Builds the four static Piazzolla faces the iOS app bundles.

The source is the two variable fonts in the google/fonts repository, under
ofl/piazzolla/ (axes: optical size 8 to 30, weight 100 to 900). Each face pins the
optical size at 18, as the web build does, and one weight. Nothing is subset: the
faces keep every script upstream has, Cyrillic and Greek included.

    python3 -m venv /tmp/fonts-venv && /tmp/fonts-venv/bin/pip install fonttools==4.60.2
    /tmp/fonts-venv/bin/python ios/scripts/build-fonts.py <folder with the two upstream TTFs>

The folder must hold `Piazzolla[opsz,wght].ttf` and `Piazzolla-Italic[opsz,wght].ttf`.
Output goes to ios/Yidhan/Fonts/. Copy upstream's OFL.txt there as piazzolla-OFL.txt.

The files in the repo were built on 2026-12-19 from google/fonts commit f9f88c84
(the last to touch ofl/piazzolla). SHA-256 of the sources:
    b6b6451daba93a4b71f88ca8e37a66c3fd2b4e57ec54a407cddf6ae65b62c7b7  Piazzolla[opsz,wght].ttf
    ffeb38d0c9b332f6ef685352bfbae5e65775ccdc2ae142f49ac8ed2d7d215268  Piazzolla-Italic[opsz,wght].ttf

The script prints each face's PostScript name. Those names are what the app asks iOS
for (`AppFonts.swift`); `ios/scripts/check-fonts.swift` fails the build if they drift.
"""

import sys
from pathlib import Path

from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

OPTICAL_SIZE = 18
OUT = Path(__file__).resolve().parent.parent / "Yidhan" / "Fonts"

# (source file, weight, output file)
FACES = [
    ("Piazzolla[opsz,wght].ttf", 400, "Piazzolla-Regular.ttf"),
    ("Piazzolla[opsz,wght].ttf", 600, "Piazzolla-SemiBold.ttf"),
    ("Piazzolla-Italic[opsz,wght].ttf", 400, "Piazzolla-Italic.ttf"),
    ("Piazzolla-Italic[opsz,wght].ttf", 600, "Piazzolla-SemiBoldItalic.ttf"),
]


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    source = Path(sys.argv[1])
    for file, weight, out in FACES:
        font = TTFont(source / file)
        # Two passes. Upstream's STAT table names optical sizes 8, 14 and 30 only, so
        # `updateFontNames=True` refuses to pin 18. The weight is pinned first, with the
        # names updated from it; the optical size is pinned second and leaves the names
        # alone, so no face carries a size in its name.
        named = instantiateVariableFont(font, {"wght": weight}, updateFontNames=True)
        static = instantiateVariableFont(named, {"opsz": OPTICAL_SIZE})
        static.save(OUT / out)
        names = static["name"]
        print(
            f"{out}: PostScript {names.getDebugName(6)!r}, family {names.getDebugName(1)!r}, "
            f"style {names.getDebugName(2)!r}, typographic {names.getDebugName(16)!r} / "
            f"{names.getDebugName(17)!r}, {len(static.getBestCmap())} code points"
        )


if __name__ == "__main__":
    main()
