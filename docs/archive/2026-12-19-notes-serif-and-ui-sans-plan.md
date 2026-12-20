Status: COMPLETE
Last verified: 2026-12-20

# Type: Piazzolla for notes, Commissioner for the interface

A plan to replace Newsreader with Piazzolla, and to set the interface in a sans,
Commissioner. The owner accepted it on 2026-12-19 (`DECISIONS.md`, same date) and
raised `MAX_ACTIVE_PLANS` to 4 so it can run beside the launch and iOS plans.

This reverses the type part of the one-serif decision (`DECISIONS.md`, 2026-11-09) and
takes the step the 2026-12-16 entry named as next. Both entries carry a dated erratum.
The 2026-11-09 entry is not Superseded: its colour, texture and monospace parts still
hold.

## Progress

- [x] Step 1 (Piazzolla replaces Newsreader, web): merged as #388 on 2026-12-20. Measured:
  latin roman 29.1 KB, latin italic 30.0 KB, all fourteen files 247.1 KB. No display
  cut ships: at optical size 30 it differed from the text cut only in spacing, about
  4.5% tighter. Big titles are the text family at weight 550. Landing total in the
  browser 190.7 to 157.9 KB (limit now 159); precache 1092.4 to 1068.8 KB (limit now
  1070). Piazzolla's average letter is 0.66 of the width of "0", so the public pages
  cap at 45ch. The files Google serves have no small capitals, though upstream does.
- [x] Step 4, serif half (Piazzolla replaces Newsreader, iOS): merged as #387. The four
  bundled faces are Piazzolla at optical size 18, weights 400 and 600, roman and
  italic, with every script upstream has. Sizes went back 2pt to iOS's own (note text
  17), chosen by the owner from simulator screenshots on 2026-12-20. Lines are set to
  19/17 of the size, the height Newsreader gave them, because Piazzolla's own line is
  1.42 em.
- [x] Step 2 (split the tokens): merged as #391 on 2026-12-20. `--font-note` and `--font-ui`
  replace `--font-body`, both still the serif; `body` defaults to `--font-ui`. 36
  screenshots (landing, library in cards and list, editor, editor in Courier Prime,
  sign-in, privacy, changelog, 404; laptop and phone; light and dark) are identical
  before and after. Beyond the table: the public pages' prose, the changelog and
  roadmap item text, and the landing paragraphs and sample notes are `--font-note`;
  the landing's labels, sample-app controls and footer links are `--font-ui`.
- [x] Step 4, interface (Commissioner on iOS): merged as #392. Open question 1 was answered
  on 2026-12-20 with the recommendation: bundle Commissioner. Two faces, 400 and 600,
  roman only, the plain design, 175 KB each. Its own line, 1.22 em, is kept; only
  Piazzolla takes the 19/17 line. Dates lose their italic on iOS here, ahead of step 3.
- [x] Step 3 (Commissioner for the interface): merged as #395 on 2026-12-20. The owner confirmed the budget numbers the same day. Roman only,
  weights 400 to 700, flare, volume and slant at their defaults, in the six subsets
  Google has (no Greek-extended): 132.4 KB in all, latin 32.8 KB. The landing page
  preloads the latin file. Landing total in the browser 157.9 to 191.0 KB (limit 192);
  precache 1069.2 to 1203.8 KB (limit and target 1205, since a limit may not pass its
  target). Sizes unchanged: at 390 and 1280 no interface text on the library, list,
  editor, tag picker, landing or sign-in wraps or clips compared with the serif. Dates
  and the shortcut section labels lost their italic; the Italic button keeps its
  slanted "I". The step 5 docs ride in the same PR.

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
- **Newsreader goes completely** (owner, 2026-12-19). It is not kept as a writing-font
  choice. A writer whose setting is `serif` gets Piazzolla.
- **Literata's Cyrillic and Greek fallback files go; Literata stays as a writing-font
  choice** (owner, 2026-12-19). Piazzolla covers those scripts. Only the `Literata
  Latin` family remains.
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
  optical size pinned at 18, in all seven subsets it has (Latin, Latin-extended,
  Vietnamese, Cyrillic, Cyrillic-extended, Greek, Greek-extended).
- Decide the big-title cut by eye. Piazzolla's optical-size axis stops at 30, where
  Newsreader's display cut is 72, so a cut at 30 may look little different from the
  text cut at 18. If the difference does not show at title size, ship no display file
  and tune `--font-title` by weight and tracking. This choice decides the landing
  budget; see "Budgets".
- Remove Literata's Cyrillic and Greek fallback files, their `@font-face` rules, and
  Literata from the `--font-serif` stack. Keep `Literata Latin` and the `literata`
  writing-font option.
- Update `src/fonts.css`, the `--font-serif` and `--font-title` stacks in
  `src/index.css`, the preload links and inline `@font-face` rules in `index.html`,
  and `LandingPage.tsx` with them.
- Remove the Newsreader files and licence. Add Piazzolla's licence to
  `public/licenses/fonts/`.
- Regenerate the OG image and brand exports that set Newsreader
  (`scripts/generate-og-image.ts`, `scripts/brand/flatten.py`,
  `images/brand/export/og-tagline.svg`).
- Re-measure `landingPageTotal` and `precache` in `scripts/bundle-budget.json`, and
  lower any limit the rule in that file says must follow its measurement down.
- Update the tests that name Newsreader files and families; "Tests" lists them.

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
- Interface font on iOS: Commissioner, bundled (open question 1, answered 2026-12-20).
- PDF export (`NotePDF.swift`) follows the note font.

**5. Docs, in the PR that ships each change.**

- `DESIGN.md` typography section and its iOS paragraph.
- `DECISIONS.md`: the new entry, and errata on 2026-11-09 and 2026-12-16.
- `docs/progress.md` and a `src/data/changelog.ts` entry.
- `README.md` and `PRODUCT.md` where they name Newsreader.
- This plan flips to COMPLETE and moves to `docs/archive/`.

## Budgets

Sizes are woff2 files as stored, in KB. The Piazzolla figures come from the Gemini
review of this plan (2026-12-19), which trimmed the files in memory with `fonttools`
the way `build-fonts.py` does. They were not re-measured here. Commissioner's figure is
the Latin file from the trial, not yet trimmed by the script.

| File | Now (Newsreader) | Piazzolla |
|---|---|---|
| Roman, Latin | 38.7 | 29.0 |
| Italic, Latin | 42.6 | 30.0 |
| Display cut, Latin | 23.2 (optical size 72) | 17.5 (optical size 30, weight 500) |

**Landing preloads** (roman plus the display cut today, 61.9):

| | Total | Against today |
|---|---|---|
| After step 1, with a display cut | 46.5 | 15.4 less |
| After step 1, without | 29.0 | 32.9 less |
| After step 3, with a display cut and Commissioner (about 35.8) | about 82 | about 20 more |
| After step 3, without a display cut | about 65 | about 3 more |

So step 1 frees landing weight, and step 3 spends it. `landingPageTotal` is at its
target of 309 with no headroom today. Whether step 3 fits depends on the display cut
and on whether the landing page loads Commissioner above the fold at all (open
question 2). If the end state is over 309, it needs a saving or an owner-approved raise
recorded in `DECISIONS.md`. Do not let step 1's lower measurement be read as room that
step 3 may then take without that decision.

**Precache.** All of Piazzolla (fourteen text files and one display cut) is about 249.
It replaces Newsreader (172) and Literata's fallback files (99): about 21 less after
step 1. Commissioner then adds six subsets
(it has no Greek-extended) of unmeasured size in step 3.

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
- Tests that name Newsreader and change in step 1:
  - `e2e/fonts.spec.ts`: the file names it waits for, the family the italic draws
    with (`/^Newsreader\b/`, the trimmed file names itself after its optical size),
    and the `Newsreader Display` title checks. Those last go if no display cut ships.
  - `e2e-sw/first-visit.spec.ts`: the `newsreader-(roman|italic|display-roman)-latin-`
    patterns that define which fonts a first visit may fetch, and the family checks.
  - `src/components/publicPageMeasure.test.ts`: it assumes Newsreader's average letter
    is 0.7 of the width of "0". Re-measure that ratio for Piazzolla in the browser and
    re-check that the `ch` cap on the public pages still holds 65 to 72 characters.
    Piazzolla is 7% wider, so the cap itself may need to change, not only the test.
  - `e2e/writing-experience.spec.ts` (note title family) and `EditorSettings.test.tsx`
    (the writing-font radio named "Newsreader").

Screens to check by eye on laptop and phone, light and dark: landing, sign-in, library
in cards and list, editor, focus mode, settings, a dialog, the shared note page, a
locked note card, the conflict screen.

## Open questions for the owner

1. Answered 2026-12-20: iOS bundles Commissioner (`DECISIONS.md`, same date).
2. ~~**Landing body copy: serif or sans?**~~ Answered 2026-12-20: serif; see below.
3. **One more look at Atkinson?** Only if it turns out to have a plain zero.

Answered on 2026-12-20: landing body copy stays serif and only the landing's buttons
are interface text (open question 2, owner). Step 2 sets it that way.

Answered on 2026-12-19 and moved to "What is decided": Newsreader does not stay as a
writing-font choice; Literata stays as a choice and loses its fallback files. Nothing
now blocks step 1.

## Checked in review

The Gemini review of 2026-12-19 checked these against the `google/fonts` repository.
They were not re-checked here.

- Piazzolla has seven subsets: Latin, Latin-extended, Vietnamese, Cyrillic,
  Cyrillic-extended, Greek, Greek-extended.
- Piazzolla has an optical-size axis, 8 to 30, and a weight axis.
- Commissioner has six subsets: the same without Greek-extended. A note in polytonic
  Greek would fall to the system font in the interface; note text is not affected.
- Both are under the OFL (`ofl/piazzolla/OFL.txt`, `ofl/commissioner/OFL.txt`).

The review's findings about the three test files were checked against the code and
hold. It also asked for the active-plan cap to be checked: `.githooks/pre-commit` has
`MAX_ACTIVE_PLANS=2` (`DECISIONS.md`, 2026-12-11), as this plan says.

## Not verified

- Commissioner's file sizes once trimmed by `build-fonts.py`.
- Whether Commissioner has an italic or slant. The plan needs none in the interface.
- Whether Piazzolla has real small capitals.
- Whether a display cut at optical size 30 looks different enough from 18 to ship.
- Whether Atkinson Hyperlegible Next has an alternate plain zero.
- Settings and the landing page in the trial fonts. They were not screenshotted.
- Piazzolla and Commissioner on iOS, including the largest Dynamic Type sizes. Nothing
  was built there.
