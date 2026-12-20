Status: PROPOSAL
Last verified: 2026-12-19

# Type: Piazzolla for notes, Commissioner for the interface

A plan to replace Newsreader with Piazzolla, and to set the interface in a sans,
Commissioner. Nothing here is implemented. It stays a PROPOSAL until the owner accepts
it and an ACTIVE slot is free: two plans are ACTIVE today and `MAX_ACTIVE_PLANS` is 2.

This reverses the type part of the one-serif decision (`DECISIONS.md`, 2026-11-09) and
takes the step the 2026-12-16 entry named as next. When the owner accepts the plan,
append a new `DECISIONS.md` entry and add a dated erratum to those two. Do not flip
the 2026-11-09 entry to Superseded: its colour, texture and monospace parts still hold.

## Why

The owner is not satisfied with the fonts. The ask is a look other apps do not have
that is still easy to read on laptops and phones.

- Newsreader's lowercase is 0.426 of the point size. Small text reads small, which is
  what the iOS designer reported (`DECISIONS.md`, 2026-12-16).
- Small interface text (dates, tags, counts, toolbar labels) is clearer in a sans than
  in any serif tried. The owner saw this on the real app and chose the pairing.

## What was measured

Measured in Chrome on 2026-12-19 from Latin woff2 files, weight 400. The method gave
0.426 for Newsreader, the figure already on record, so it holds.

| Font | Lowercase height | vs Newsreader | Width per letter |
|---|---|---|---|
| Newsreader (now) | 0.426 | | 0.414 |
| Piazzolla | 0.487 | +14% | 0.443 |
| Commissioner | 0.499 | +17% | 0.456 |
| Faustina | 0.494 | +16% | 0.421 |
| Atkinson Hyperlegible Next | 0.496 | +16% | 0.450 |

Piazzolla and Commissioner are within 3% of each other in lowercase height, so a date
next to a title sits level without size corrections.

The trial ran on `/demo` in the dev server. A style overlay set the trial fonts, with
no source change. Screens: library and editor, laptop (1280) and phone (390), light,
and the phone library in dark. The screenshots are not in the repo. To repeat it, serve
the trial woff2 files from a temporary folder under `public/`, inject `@font-face`
rules and token overrides with Playwright's `addStyleTag`, and delete the folder after.

## What is decided

- **Notes are set in Piazzolla.** It replaces Newsreader everywhere Newsreader is used
  for the writer's words.
- **The interface is set in Commissioner.**
- Courier Prime stays the monospace. The wordmark stays Fraunces, drawn as paths.
- Fonts stay self-hosted. Every invariant in `CLAUDE.md` under "Fonts are self-hosted"
  holds for the new files, licences included.

## What was rejected

- **Piazzolla for every word.** It fixes note text but small labels are still a serif
  at 12 to 14px. It remains the fallback: step 1 below ships exactly this, and the
  work can stop there if the sans disappoints in review.
- **Petrona, Labrada, Alegreya.** Lowercase 4 to 7% taller than Newsreader, too little
  to fix the problem. Labrada and Alegreya also set old-style digits in running text.
- **Bitter and Charter.** Readable but common. Charter ships with iOS, has only two
  weights in the files tried, and is not under the OFL.
- **Besley.** The most unlike other apps, but 23% wider than Newsreader, which costs
  words per line on a phone.
- **Faustina.** A close second for notes: as narrow as Newsreader and taller. Quieter
  than Piazzolla, and the owner wants character.
- **Atkinson Hyperlegible Next for the interface.** More character than Commissioner,
  but its zero has a slash, so "+10" and dates look technical. Worth one more look if
  it has a plain zero (see "Not verified").
- **Inclusive Sans and Golos Text.** Both wide: the phone library subtitle wrapped to
  two lines. Inclusive Sans's single-storey "a" looked childlike beside the serif.

## Which words get which font

The rule: **words the writer wrote, and headings, are serif. Words you press or scan
are sans.**

| Serif (Piazzolla) | Sans (Commissioner) |
|---|---|
| Note title and note text in the editor | Buttons, links that act, menus |
| Card and list-row title and excerpt | Tags, the tag filter row, "Add tag" |
| The reader, the shared note page `/s/*` | Dates, relative times, counts ("4 notes") |
| Print, PDF and HTML export | Save and sync words ("Saved here", "Synced") |
| Section and chapter headings ("This week") | Search box, forms, inputs, placeholders |
| Dialog and page headings | Settings rows, hints, toasts, banners, errors |
| Landing headline and landing sheet headings | Editor toolbar labels |
| Conflict previews of note content | Landing body copy and landing buttons |

Two cases to settle by screenshot, not by rule:

- **Landing body copy.** Sans by the rule. If the landing page then reads as a
  template (the risk the 2026-11-09 entry named), set its paragraphs in serif and keep
  only its buttons in sans.
- **Empty states** ("Your notes await"). The heading is serif; the line under it is
  sans.

## How the tokens change

Today `--font-display` and `--font-body` are both aliases of `--font-serif`. About 280
rules and classes use `--font-body` and about 80 use `--font-display`, and
`--font-body` covers note text and interface text alike. So the split is an audit, not
a one-line change.

- Add `--font-ui` and `--font-note`.
- `--font-note`: the writer's words. `--font-display` and `--font-title`: headings.
  All three resolve to the serif stack.
- `--font-ui`: everything in the sans column above.
- `--font-body` is retired. Every use moves to `--font-note` or `--font-ui`. Leaving it
  as an alias would hide uses nobody decided.
- `body` defaults to `--font-ui`, so a new component is sans unless it says otherwise.
- The writing-font setting (`src/editor/writingFont.ts`) keeps overriding the note body
  only. Its `serif` option becomes Piazzolla.

## Rules that change in `DESIGN.md`

- "Newsreader for everything" and "no sans-serif anywhere" go. The table above replaces
  them.
- **Italic for dates goes.** Dates and relative times are sans and upright. Italic
  remains for emphasis inside notes.
- "No capital-letter labels", sentence case, minimum sizes and "controls are firmer
  than metadata" stay as they are.
- The small-capitals rule is re-checked against Piazzolla. If it has real small
  capitals the rule still stands, for a different reason: nobody asked for them.
- Body weight and `--note-weight` in dark are re-tuned by eye. Piazzolla's note title
  looked lighter than Newsreader's display cut in the trial.

## Steps

Each step is its own PR. The work touches `index.html`, the precache and the first-visit
budgets, and is well over 500 lines in total.

**1. Piazzolla replaces Newsreader. Still one serif.**

- Extend `scripts/build-fonts.py` for Piazzolla: roman and italic, weights 400 to 700,
  the same subsets Newsreader has, plus Cyrillic and Greek if it has them.
- Decide the big-title cut. If Piazzolla's optical-size axis is in the served files,
  cut a display instance as Newsreader has; if not, tune `--font-title` by weight and
  tracking alone.
- Update `src/fonts.css`, the `--font-serif` and `--font-title` stacks in
  `src/index.css`, the preload links and inline `@font-face` rules in `index.html`,
  and `LandingPage.tsx` with them.
- Remove the Newsreader files and licence. Add Piazzolla's licence to
  `public/licenses/fonts/`.
- Regenerate the OG image and brand exports that set Newsreader
  (`scripts/generate-og-image.ts`, `scripts/brand/flatten.py`,
  `images/brand/export/og-tagline.svg`).
- Re-measure `landingPageTotal` and `precache` in `scripts/bundle-budget.json`.

This step is shippable alone and already fixes most of the readability complaint.

**2. Split the tokens, with no visible change.**

- Add `--font-ui` and `--font-note`, both still the serif. Move every `--font-body`
  use to one or the other, using the table above. Remove `--font-body`.
- The check is that screenshots before and after are identical. This keeps the audit
  reviewable apart from the look.

**3. Turn the sans on.**

- Build Commissioner: roman, weights 400 to 700, Latin and Latin-extended, plus
  Cyrillic and Greek.
- Point `--font-ui` at it. Add its files, licence, and preload if the landing page
  uses it above the fold.
- Remove the italic from dates. Update `index.html` and `boot` styles to match
  `LandingPage.tsx`.
- Re-measure both budgets.

**4. iOS.**

- Replace the bundled Newsreader instances in `ios/Yidhan/Fonts/` and the names in
  `AppFonts.swift`, `ReadingFonts.swift` and `Info.plist`.
- Revisit the sizes. They were raised about 2pt on 2026-12-16 because of Newsreader's
  short lowercase; Piazzolla is 14% taller, so some may come back down. Choose from
  simulator screenshots at the default and the largest Dynamic Type sizes.
- Interface font on iOS: see open question 2.
- PDF export (`NotePDF.swift`) follows the note font.

**5. Docs, in the PR that ships each change.**

- `DESIGN.md` typography section and its iOS paragraph.
- `DECISIONS.md`: the new entry, and errata on 2026-11-09 and 2026-12-16.
- `docs/progress.md` and a `src/data/changelog.ts` entry.
- `README.md` and `PRODUCT.md` where they name Newsreader.
- This plan flips to COMPLETE and moves to `docs/archive/`.

## Budgets

Sizes are the woff2 files as stored, in KB. New-font figures are the Latin files used
in the trial; real figures come from `build-fonts.py`.

| | Now | After |
|---|---|---|
| Landing preloads | Newsreader roman 38.7 + display 23.2 = 61.9 | Piazzolla roman 31.1 + Commissioner 35.8 = 66.9, more with a display cut |
| Newsreader in the precache | 171.9 across seven files | 0 |
| Piazzolla Latin roman and italic | | 63.6, plus other subsets |
| Commissioner Latin | | 35.8, plus other subsets |

`landingPageTotal` is at its target of 309 with no headroom, so about 5 KB more on the
landing page needs either a saving or an owner-approved raise recorded in
`DECISIONS.md`. The precache should fall or hold. If Piazzolla covers Cyrillic and
Greek, the Literata fallback files (about 99 KB) can go too; see open question 3.

## Tests

Write the "should not fire" cases first.

- **The sans does not reach the writer's words:** note title, note text, card title and
  excerpt, the reader, the shared note page, conflict previews.
- **The sans does not reach output:** printed notes, PDF and HTML export still use the
  note font.
- **The serif does not reach controls:** a button, a tag, a date, a toolbar label and a
  settings row each compute to the interface font.
- **The writing-font choice still wins and stays in its lane:** with `mono` or
  `literata` chosen, the note body changes and nothing else does, in the editor and
  after a remount.
- **A Latin page fetches no Cyrillic or Greek file.** A Cyrillic note fetches only the
  subset it needs.
- **Nothing fetches from Google.** `e2e/fonts.spec.ts` and the `font-src 'self'` header
  already cover this; keep them passing.
- **The landing shell matches the app:** the font the static shell paints with is the
  font React renders with, so there is no swap on mount. Cover the JavaScript-off
  documents for the public pages too.
- **`PublicShell` stays inside its budget** and the service-worker suite
  (`npm run e2e:sw`, `e2e-sw/first-visit.spec.ts`) passes with the new preloads.
- `src/fonts.test.ts` checks the new declarations and unicode ranges.
- Update the tests that name Newsreader: `EditorSettings.test.tsx`,
  `publicPageMeasure.test.ts`, `e2e/writing-experience.spec.ts`.

Screens to check by eye on laptop and phone, light and dark: landing, sign-in, library
in cards and list, editor, focus mode, settings, a dialog, the shared note page, a
locked note card, the conflict screen.

## Open questions for the owner

1. **Does Newsreader stay as a writing-font choice?** Recommended: no. Keeping it costs
   about 81 KB of precache for a font the app is moving away from. A writer who chose
   `serif` simply gets Piazzolla.
2. **Which interface font on iOS?** Recommended: bundle Commissioner, so both apps look
   like the same product. The system font is the cheaper option and the one the
   2026-12-16 entry considered, but it is the font every other iOS app uses.
3. **Does Literata stay?** If Piazzolla covers Cyrillic and Greek, Literata is no
   longer needed as a fallback. It would remain only as a writing-font choice (75 KB).
   Recommended: keep it as a choice, drop the fallback files.
4. **Landing body copy: serif or sans?** Decide from screenshots in step 3.
5. **One more look at Atkinson?** Only if it turns out to have a plain zero.

## Not verified

- That Piazzolla covers Cyrillic, Greek and Vietnamese. The trial files were Latin only.
- That the Piazzolla files Google serves carry an optical-size axis, and what a pinned
  display cut would weigh.
- Commissioner's licence. It is believed to be the OFL; read the upstream licence
  before adding the files.
- Whether Commissioner has an italic or slant. The plan needs none in the interface.
- Whether Atkinson Hyperlegible Next has an alternate plain zero.
- Final file sizes. The trial files were narrowed to weights 400 to 700 by another
  tool, not by `build-fonts.py`.
- Settings and the landing page in the trial fonts. They were not screenshotted.
- Piazzolla and Commissioner on iOS. Nothing was built there.
