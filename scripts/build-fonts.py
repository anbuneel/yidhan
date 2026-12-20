"""Download and trim the self-hosted fonts in src/assets/fonts/.

Run by hand when a font changes, then commit the output:

    pip install fonttools brotli
    python scripts/build-fonts.py              # every family
    python scripts/build-fonts.py piazzolla    # only the named ones

It fetches the woff2 subsets Google Fonts serves (one file per unicode-range
subset), then pins the optical-size axis and narrows the weight axis to cut
the file size. Full Piazzolla latin is far larger than the first-visit budget
(scripts/bundle-budget.json) has room for. The browser never fetches from
Google: this script runs once, offline from the app.

The unicode-range for each output file is printed so src/fonts.css can be
checked against it. Licences: public/licenses/fonts/.
"""

import io
import re
import sys
import urllib.request
from pathlib import Path

from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

OUT = Path(__file__).resolve().parent.parent / "src" / "assets" / "fonts"
UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"

# Text optical size. Piazzolla's axis runs 8 to 30, so there is no separate
# display cut: at title size a cut at 30 is not visibly different from this one
# (docs/plans/2026-12-19-notes-serif-and-ui-sans-plan.md, step 1).
OPSZ = 18
WEIGHTS = (400, 700)

# Axis limits per trimmed family. An axis left out keeps the file's own range.
SERIF_AXES = {"opsz": OPSZ, "wght": WEIGHTS}
# Commissioner: asked for by weight only, Google serves its flare, volume and slant
# axes fixed at their defaults (a plain, upright sans). The pins below only matter
# if a file ever arrives with those axes. Only weight stays variable.
SANS_AXES = {"FLAR": 0, "VOLM": 0, "slnt": 0, "wght": WEIGHTS}

FAMILIES = [
    # (file prefix, Google Fonts css2 query, subsets to keep or None for all,
    #  axis limits or None to keep the file as served)
    # All seven subsets: latin, latin-ext, vietnamese, cyrillic, cyrillic-ext,
    # greek, greek-ext.
    ("piazzolla", "Piazzolla:ital,opsz,wght@0,8..30,100..900;1,8..30,100..900", None, SERIF_AXES),
    # The interface sans (type plan, step 3). Roman only: the interface sets no
    # italic. Six subsets, all Google has: no Greek-extended.
    ("commissioner", "Commissioner:wght@100..900", None, SANS_AXES),
    ("courier-prime", "Courier+Prime:ital,wght@0,400;0,700;1,400", None, None),
    # Literata is a writing font only (src/fonts.css, 'Literata Latin'), so it
    # ships latin alone. Other scripts fall to Piazzolla.
    ("literata", "Literata:ital,opsz,wght@0,7..72,200..900;1,7..72,200..900", {"latin"}, SERIF_AXES),
]


def fetch(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req) as res:
        return res.read()


def variant(prefix: str, style: str, weight: str) -> str:
    if prefix == "courier-prime":
        if style == "italic":
            return "italic"
        return {"400": "regular", "700": "bold"}[weight]
    return "roman" if style == "normal" else "italic"


def main() -> int:
    OUT.mkdir(parents=True, exist_ok=True)
    only = set(sys.argv[1:])
    unknown = only - {family[0] for family in FAMILIES}
    if unknown:
        print(f"Unknown family: {', '.join(sorted(unknown))}", file=sys.stderr)
        return 1
    for prefix, query, keep, axes in FAMILIES:
        if only and prefix not in only:
            continue
        css = fetch(f"https://fonts.googleapis.com/css2?family={query}&display=swap").decode()
        for m in re.finditer(r"/\* ([\w-]+) \*/\s*@font-face \{(.*?)\}", css, re.S):
            subset, body = m.group(1), m.group(2)
            if keep and subset not in keep:
                continue
            style = re.search(r"font-style: (\w+)", body).group(1)
            weight = re.search(r"font-weight: ([\d ]+);", body).group(1).strip()
            url = re.search(r"url\((.*?)\)", body).group(1)
            urange = re.search(r"unicode-range: (.*?);", body).group(1)
            font = TTFont(io.BytesIO(fetch(url)))
            if axes:
                font = instantiateVariableFont(font, {tag: axes[tag] for tag in axes if tag in {a.axisTag for a in font["fvar"].axes}})
            font.flavor = "woff2"
            name = f"{prefix}-{variant(prefix, style, weight)}-{subset}.woff2"
            font.save(OUT / name)
            print(f"{name}  {(OUT / name).stat().st_size} B  {urange}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
