Status: COMPLETE
Last verified: 2026-12-12

# Writing experience: five changes from the iA Writer comparison

The owner asked for these on 2026-12-12. All are built. The owner chose full-width lines in focus mode over the
75 to 80 characters recommended below (`DECISIONS.md`, 2026-12-12). Kept as written.

## Changes

### 1. Selection and sentence counts

The writing-details popover (`EditorMetrics.tsx`, `src/editor/writingMetrics.ts`) adds a
sentence count. With text selected, it shows the selection against the total
("12 of 340 words"). Nothing new appears on the page.

Done when: words, characters and sentences are right for a selection and for the whole
note. Check: an empty selection, a selection across lists and headings, text with no full
stop, Tamil and CJK text, and a tap on the icon on a phone (it may clear the selection).

### 2. Three writing fonts

Settings → Editor adds a font choice for the note body, saved per device. It covers the
font part of roadmap item 109. Page width and text size already ship.

Proposed, not yet confirmed: Newsreader (default), Literata, Courier Prime. All are
serif. Courier Prime already ships. Literata ships only its Cyrillic and Greek subsets,
so it needs Latin ones, and the precache budget must still pass. The landing page, public
pages and shared notes do not change.

`DESIGN.md` (Typography) limits Courier Prime to code and the recovery key, and allows no
sans-serif. Update it and add a `DECISIONS.md` entry when this is built.

### 3. Paragraph dimming in focus mode

Focus mode today hides the chrome only. It also dims every block except the one holding
the caret. Use an editor decoration, with no React re-render per keystroke.

Done when: the current paragraph or list item is at full strength and follows the caret.
Check: a selection across blocks, find and replace, a blurred editor, leaving focus mode,
switching notes, the phone, and reduced motion.

Sentence-level dimming and typewriter mode are not part of this.

### 4. Print and PDF (roadmap item 91)

Done when: a 3,000-word note prints with headings, lists and code intact and no app
chrome. Printing from focus mode must not print dimmed text. A locked note prints no
content.

### 5. Focus mode fills the screen

The sheet's edges go and the page takes the whole window. **Open: how long the text lines
are.**

Measured 2026-12-12 at a 1440px window, default text size:

| Text column | Characters per line, about |
|---|---|
| Default width, today | 103 |
| Wide setting | 140 |
| Edge to edge, 80px margins | 160 |

Recommended: fill the screen and hold the text at 75 to 80 characters. iA Writer offers
64, 72 or 80.

## Order

1, then 3 and 5 together, then 4, then 2. Item 2 is last because it needs new font files.
