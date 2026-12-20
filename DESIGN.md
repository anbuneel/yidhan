# Design system

The visual system as rules. Screen-by-screen layout lives in `docs/ui-layout.md`;
any inventory of what a component currently renders is derivable from the component
itself and is deliberately not here.

## Aesthetic direction

A calm page: the writer's words in a serif, the interface in a quiet sans
(`DECISIONS.md`, 2026-12-19). In daylight the page is the
pale, cool white of a leaf that has just opened; at night it is a deep green-black.
Solid sheets sit on top, and there is one green, turned toward leaf (`DECISIONS.md`,
2026-11-10). Green is the spring in the name and marigold is the brightness, so marigold
is the logo's sun and the glow in the editor. Hierarchy comes from size, weight and
the serif against the sans, not from colour.

Earlier framings are retired: the Japanese one (kintsugi, wabi-sabi, the enso) and
Bright Spring. Do not cite them as direction.

**Anti-references, and this matters more than the references:** Notion, Obsidian,
Bear, iA Writer, Apple Notes. Yidhan should not look or feel like any of them. No
sidebar-heavy layouts, no feature density, no tech-forward aesthetics.

## Principles

1. **Restraint over features.** Every element must earn its place. When in doubt,
   leave it out.
2. **Quiet over bold.** No bold colour. Green is the one working colour. Marigold has
   two jobs outside the logo: the mark on a pinned note (see Logo) and the editor glow. The
  landing page also draws the logo's sun large, twice (see Landing page).
3. **Calm over engagement.** The interface should lower the heart rate, not raise
   it.
4. **Craft over convention.** Sweat the details others skip.
5. **Honesty over decoration.** Empty states are honest, not hidden. Surfaces feel
   like real materials.

## Tokens

All colour, type and radius values are CSS custom properties in `src/index.css`.
Colours come from `src/themes/`. `npm run theme:generate` writes them into the
generated block, and `src/themes/themeCss.test.ts` fails if the block is stale. Do not
hand-edit it. **Never hardcode a colour**: the theme system is the only source of
colour truth.

Rules the contrast numbers force (`src/themes/contrast.test.ts` checks them):

- **Green as text uses `--color-accent-text`.** `--color-accent` is for fills and
  marks. In light it falls to 4.39:1 on the tinted surface.
- **Marigold (`--color-brand-marigold`, `#F2A21B`) is never text on the light page**
  (1.94:1). It is a fill, in the logo and the pinned mark, and at 8% in the editor glow.
  On the white card it is 2.11:1, so the pinned mark's shape carries the meaning, not
  its colour (see Logo).
- **`--color-glass-border` is a hairline**, for dividers and card outlines only. Input
  borders use `--color-input-border`, at 3:1 or better.
- **Note text has its own colour and weight**: `--color-text-note` and `--note-weight`
  (400 in light, 430 in dark, because light strokes fade on a dark page).
- **Placeholders use `--color-text-placeholder`**, at 4.5:1 on every surface, set once
  on `::placeholder` at full opacity. Never fade a placeholder or a line of text with
  `opacity`; pick the text token that passes.
- **An icon that is always on screen is never faded below 3:1.** Touch has no hover, so
  the unpinned pin and the delete icon on a note card or a list row show there at full opacity in
  `--color-input-border`. Tertiary text at 40% was 1.8:1. On a pointer device they stay
  hidden until the card is hovered.

The logo greens are `--color-brand-leaf` (the theme accent) and
`--color-brand-leaf-deep` (`#163026`, the icon tile).

### Radius

| Token | Value | Use |
|---|---|---|
| `--radius-card` | `2px 24px 4px 24px` | The leaf corner. Note cards, the editor sheet, and the landing page's sheet and library picture only. A list row is not a card and has no corner |
| `--radius-button` | `8px` | Every text button: Sign in, New note, Try writing, dialog and Settings actions |
| `--radius-input` | `8px` | Inputs |
| `--radius-plain` | `12px` | Modals, menus, toolbars, popovers, panels |
| `rounded-full` + `size-*` | circle | Icon-only buttons |

Text buttons use `rounded-[var(--radius-button)]` or `var(--radius-button)`. Never
`rounded-lg`: the app sets `--radius-lg` to 12px, so it is a panel corner, not a button
one. There is no pill. Filters (the tag bar, the library Arrange row) are plain text with
an underline on the active option, not chips. `src/test/buttonShape.test.ts` fails on a
pill or 12px text button and on `--radius-pill` anywhere.

Nothing else takes the leaf corner. A modal, a button or a tag never does.

## Themes

Two themes in `src/themes/`: **Light** (`light.ts`) and **Dark** (`dark.ts`). Stored
values are `light` and `dark`. A first visit follows the device setting; dark is the
fallback when the device states none. Preview generated CSS without writing via
`npm run theme:preview`.

| Token | Light | Dark |
|---|---|---|
| Page (`bgPrimary`) | `#F2F7F0` | `#151C18` |
| Card and sheet (`cardBg`) | `#FFFFFF` | `#1D2922` |
| Tinted surface (`bgTertiary`) | `#E5EEE1` | `#1F2C25` |
| Text | `#14241C` | `#E6E3DC` |
| Note text | `#22332A` | `#D3D2CA` |
| Accent | `#357A45` | `#8FC79A` |
| Accent as text | `#2A6638` | `#A0D2A6` |
| Hairline | `#D9E4D4` | `#33423A` |

Cards and sheets are solid, so contrast is measured on them directly. The dark theme
has no shadows. Light shadows are soft and in the text's green-black. A note card's
shadow is a slight lift, not a raised block: the white sheet already separates from
the page.

## Button and accent taxonomy

Four semantic categories. **Never mix them** — this is the rule most often broken
by well-meaning edits.

| Category | Tokens | Use for |
|---|---|---|
| **CTA** | `--color-cta-bg` / `--color-cta-text` | Positive primary actions (Save, Submit, Create, Stay) |
| **Destructive** | `--color-destructive` / `--color-destructive-text` | Irreversible danger (Delete, Let go) |
| **On-accent** | `--color-accent` / `--color-on-accent` | Toggle and active indicators (toolbar bold/italic/H1) |
| **Accent as text** | `--color-accent-text` | Links and selected labels; the only accent allowed as running text. Secondary prompts beside a CTA, such as the practice space's "Create an account" |

Primary buttons must use the CTA tokens — **not** `--color-accent` with `#fff`. No
coloured glow under buttons. One filled CTA per header: a prompt to sign up never
out-weighs the main action, and only one sign-up prompt shows at a time.

A destructive item inside a menu ("Delete note" in the editor's Note actions menu) is
plain text in `--color-destructive`. `--color-destructive-text` is for text on the red
fill, not for a menu item. Delete is never a standing icon beside the way out.

A menu may hold one line of supporting text under the items it explains ("Exported
files are not encrypted."): 12px, weight 400, `--color-text-tertiary`, never faded. It
is not a menu item. Arrow keys skip it, and the items it explains point to it with
`aria-describedby`.

**The dark theme flips CTA polarity:** a light green fill with dark text, not a dark
green with white text. The reasoning, first made for gold, is in `DECISIONS.md`
(2026-03-22).

`onAccent` is per-theme: white in light, the dark page colour in dark.

## Tags

Tags are words, not chips. No border, fill, blur or coloured dot on any tag surface:
the filter row, note cards, the editor's tag control and shared letters.

- **Filter row:** tag names in `--color-text-secondary`. The active filter is the
  only coloured item: `--color-accent-text` with an underline. "All notes" and
  "+ Tag" share the same style.
- **Cards, editor and letters:** small upright names joined with ` · `, in
  `--color-text-tertiary` (secondary in the editor). Overflow shows as `+N`. A list row
  shows one name, then `+N`.
- **No tag colours in the UI.** Each tag still stores a `color` key for data and
  backup compatibility; nothing renders it, and there is no colour picker
  (`DECISIONS.md`, 2026-11-14).
- Names show as the user typed them. Do not force lowercase.

## Typography

**The writer's words in Piazzolla, the interface in Commissioner** (`DECISIONS.md`,
2026-12-19). Each rule names the role of its words, never a face:

| Role | Token | Face | Words |
|---|---|---|---|
| Note | `--font-note` | Piazzolla | The writer's words: note text, card and row titles and excerpts, the shared note page, print, conflict previews. Also long reading prose: the landing's paragraphs and the hint under its buttons, the public pages, changelog and roadmap item text |
| Interface | `--font-ui` | Commissioner | What you press or scan: buttons, menus, tags, dates, counts, save and sync words, search, forms, settings rows, hints, toasts, banners, errors, toolbar labels, the landing's labels and sample-app controls |
| Heading | `--font-display` | Piazzolla | Headings, modal and page titles |
| Big title | `--font-title` | Piazzolla at 550 | The note title, the landing headline, the landing sheet's headings |

`body` defaults to `--font-ui`, so a new component is interface text unless it says
otherwise. There is no `--font-body`. `--font-serif` and `--font-sans` are the stacks
behind the roles; only `index.css` names them.

| Family | Token | Where |
|---|---|---|
| Piazzolla, roman and italic, 400 to 700, optical size pinned at 18. Latin, Latin-extended, Vietnamese, Cyrillic and Greek | `--font-serif` | The note, heading and big-title roles. A page fetches a subset only when it holds a letter from it |
| Commissioner, roman only, 400 to 700, flare, volume and slant at their defaults. Latin, Latin-extended, Vietnamese, Cyrillic and Greek | `--font-sans` | The interface role. No italic file: the interface sets no italic. System sans behind it |
| The same family at `--title-weight` (550) | `--font-title` | Big titles: the note title, the landing headline and the landing sheet's headings. There is no display file: Piazzolla's optical-size axis stops at 30, and a cut there differed from the text cut only in spacing |
| Courier Prime, regular, italic, bold | `--font-mono` | Inline code, code blocks and the recovery key, and the note body when the writer chooses it (Settings → Editor → Writing font). Not the toolbar, the search box or status text |
| Literata, roman and italic, latin only | `Literata Latin`, in no stack | The note body when the writer picks Literata as the writing font. Other scripts fall to Piazzolla |

Rules:

- **The interface is never italic.** Dates and relative times ("Nov 11", "Just now"),
  counts and save and sync words are upright sans. Italic stays for emphasis inside
  notes, and for a few serif headings. The toolbar's Italic button shows its "I"
  slanted, as a sample of what it does.
- **No capital-letter labels.** No uppercase, no letter-spaced labels.
- **Sentence case everywhere**: buttons, headings, menu items, tabs, chapter names
  ("New note", "Sign in", "This week", "Faded notes"). Proper nouns keep their capitals
  (Yidhan, Google, GitHub, Safari).
- **No `font-variant-caps` or `small-caps`.** Piazzolla has real small capitals
  upstream, but the subsets the app ships leave them out, so the browser would fake
  them. Nobody has asked for them either.
- **Body weight is 400.** Note text in dark is 430 (`--note-weight`). Big titles are
  550 (`--title-weight`): 500 read light under Piazzolla and 600 read as bold.
- **Controls are firmer than metadata.** Anything you can press (toolbar labels, "Add
  tag", secondary links and actions) is at least 12px and weight 500. Supporting text
  (dates, counts, hints) stays 400 and is at least 12px. Footnotes are 13px or more.

**Self-hosted, never loaded from Google Fonts**: files in `src/assets/fonts/`,
declared in `src/fonts.css`, licences in `public/licenses/fonts/`. See `DECISIONS.md`
(2026-09-04) for why, and `CLAUDE.md` for the invariants. `src/fonts.test.ts` checks
the declarations. The landing page preloads the latin file of each face, because its
first screen paints both (`DECISIONS.md`, 2026-12-20).

## Texture

A faint, untinted grain sits on the page background only: 4% black in light, 5% white
in dark (`grainColor`, `noiseOpacity`). Page-level containers paint
`var(--page-background)`. A new full-page container must too, or it covers the grain
with a smooth band. Nothing sits over content. Cards, the editor sheet, modals, menus
and inputs are opaque and smooth. There are no ornaments: no three-dot marks under a note or
between sections. A divider in a note is a short centred hairline.

The editor has a faint glow that follows the viewport, from `--color-editor-glow`: the
brand marigold at 8%, in both themes. Every tint darkens the white sheet, and yellow
darkens it least, so marigold reads as warm light where green or grey reads as a smudge.
Do not swap it for the accent or a neutral shade.  A ref-based scroll handler positions it (`CLAUDE.md`). Note
cards carry a 3% accent tint at the bottom.

## Save and sync states

Colour cannot carry the meaning, because the accent is green. Each state is a roman
word plus its own small line icon (`src/components/SyncStateIcon.tsx`), in the
neutral text colour: saving, not saved, saved, synced, copied, pending, offline,
blocked. Only the blocked icon takes a colour, `--color-destructive`. "Synced" still
needs a server-confirmed content hash (`CLAUDE.md`).

## Logo

A green leaf that is also a page, in the leaf-corner shape, with text lines cut out of
it. A small marigold sun sits behind its top-left corner, with a thin gap in the page
colour between them. The sun holds no letter (`DECISIONS.md`, 2026-11-11). Beside the mark is
the lowercase "yidhan" wordmark as an SVG path, with a green y and a marigold sun as
the dot of the i. Fraunces never ships as a font. Decisions: `DECISIONS.md`,
2026-11-09.

- **Size rule** (`src/components/logoSizeRule.ts`): the small drawing to 48px, the full
  drawing from 49px. The icon tile follows the same rule.
- **Small sizes, 17 to 48px**, use a separate drawing with two text lines, a long one
  and a short one (`mark-small.svg`, `tile-dark-small.svg`). One line read as a minus
  sign. The header logo (30px on a phone, 36px from 640px) uses it. **At 16px** the
  favicon has no lines (`tile-dark-small-no-line.svg`).
- **The pinned mark** (`PinnedMark` in `src/components/NoteCard.tsx`). A pinned note
  shows a bare marigold bookmark, 13×17px with a notched foot, where the pin button
  sits. There is no disc. Apart from the editor glow, this is marigold's one job in the
  product. Do not use marigold for anything else: not highlights, not badges, not
  buttons. This is a trial (`DECISIONS.md`, 2026-12-12). Marigold is 2.11:1 on the white
  card and 7.15:1 on the dark one, so in light the mark is under 3:1. The bookmark shape
  and the button's name ("Unpin note") carry the meaning. The disc holding a deep-green
  bookmark is the design to return to if the trial ends.
- **The sun is tucked behind the leaf.** Its centre sits just outside the leaf's
  top-left corner, the same distance left as above: 4.5 in the full mark (radius 19),
  0.75 in the small one (radius 3). The leaf and a thin gap (1.75, and 0.5) hide about
  a sixth of the sun. Do not widen the gap or pull the sun out: that made it read as a
  badge stuck on the leaf.
- **The icon tile is dark green** (`#163026`), for the app icon and the favicon. The
  leaf on it is the light green.
- **Colours follow the theme.** The leaf and the y take `--color-brand-leaf`, the rest
  of the word `--color-text-primary`. Marigold is the one fixed colour. The gap and
  the lines are holes, so the page shows through.
- **Where it lives.** The header drawings are an SVG sprite in `index.html` outside
  `#root`. The landing shell and `Logo.tsx` both draw it with `<use>`. Larger marks are
  `LogoMark.tsx`. Sources are in `images/brand/source/`, exports in
  `images/brand/export/`, retired artwork in `images/brand/archive/`.
- **Regenerate**: `python scripts/brand/flatten.py` (needs `skia-pathops`), then
  `npm run icons:generate`, `npm run splash:generate` and `npm run og:generate`.

## Landing page

`DECISIONS.md`, 2026-12-17. Layout in `docs/ui-layout.md`.

- **One idea: your side and ours.** The centre line splits the headline, the sheet, the
  offer and the list of what we can see. Keep new sections on that line or on the text
  inset.
- **The logo at full size.** The sheet is the leaf, with the sun behind its top-left corner
  and the logo's thin gap between them. The sun appears once more, half set, above the
  ground. Those two are the only large marigold shapes in the product. Do not add a third.
- **Deep green is our side and the ground.** `--color-brand-leaf-deep` in both themes, with
  `--color-on-leaf-deep` for text on the sheet. On the dark page the sheet's half is lifted
  with 24% of the accent, or it blends into the card beside it. The ground and the phone
  set `data-theme="dark"`, so everything inside takes the dark tokens.
- **The search field in the library picture is round** because the app's is. It is a
  picture, not a control.
- **Motion:** the low sun settles by a few pixels as it scrolls into view. Nothing else
  moves, and it stays still under `prefers-reduced-motion`.

## Modals

All modals use the shared `.modal-backdrop` class in `src/index.css`.

**One exception:** `BottomSheet.tsx`'s mobile path uses inline styles instead,
because react-spring's animated `opacity` conflicts with `backdrop-filter`
compositing on the CSS class. Do not "fix" this by moving it onto the class.

## Styling approach

Three approaches coexist; use the right one:

- **Tailwind classes** (default) — layout, spacing, responsive breakpoints.
- **Inline `style`** — only for dynamic values driven by state/props, or a one-off
  CSS variable reference not worth a class.
- **CSS-in-JSX `<style>`** — complex selectors, keyframes, or media queries
  Tailwind cannot express.

Avoid creating inline style objects for *static* values that could be a Tailwind
class or a class in `index.css`. Inline SVGs use `strokeWidth={1.5}` consistently.

## Accessibility baseline

WCAG AA across both themes, checked by `src/themes/contrast.test.ts`.
`prefers-reduced-motion` collapses animations to 0.01ms globally. Focus-visible
rings on every interactive element. iOS safe-area insets honoured. 16px minimum
font on mobile inputs, to prevent iOS zoom; the editor title is left out of that rule
so it stays larger than the body text.

## iOS

Agreed 2026-12-15.

The iPhone app keeps the web's identity and is laid out for a phone. It follows iOS
for navigation, gestures, sheets and the keyboard, and the rules above for how things
look. Where the two meet, the look wins: a system control that cannot take the app's
fonts and the theme tokens is replaced, not kept.

- **Type.** Two families, by what the words are, as on the web. Piazzolla, the serif,
  sets the writer's words and headings: note title and text, card and row titles and
  excerpts, the reader, conflict previews, section and screen headings, navigation
  titles, and the PDF. Commissioner, the sans, sets what you press or scan: buttons,
  tags, dates and relative times, counts, save and sync words, the search field,
  forms, settings rows, hints, banners, errors, toolbar labels, bar buttons and word
  choices. The sans is the default, so text that names no font is sans. Dates are
  upright. Code is Courier Prime. The bundle holds four static Piazzolla faces (regular,
  italic, semibold, semibold italic; optical size 18) and two Commissioner faces
  (regular and semibold, roman only, the plain design), with every script upstream
  has, built by `ios/scripts/build-fonts.py`. Piazzolla replaced Newsreader on
  2026-12-19 and Commissioner joined on 2026-12-20 (`DECISIONS.md`). `AppFonts` is the
  only file that writes a font's name, and `ios/scripts/check-fonts.swift` fails CI if a
  named font is not in the built app (iOS draws a missing font as the system font and
  reports nothing), if a view builds a custom font outside `AppFonts` and
  `ReadingFonts`, or if a file that sets the writer's words names the sans.
  SF appears only on surfaces the system owns and the app cannot style: the keyboard, the share sheet, context menus, alerts.
  Every font scales with Dynamic Type through `relativeTo:`, and layouts stack at the
  accessibility sizes. `AppFonts` sets the default and the UIKit appearance at launch;
  a bar with its own background ignores that, so its title is drawn in the view.
- **Sizes.** iOS's own sizes. Note text is 17, card and row previews 15, settings rows
  and buttons 17, hints and labels 14, dates and tags 13. Nothing the app draws goes
  below 13. Newsreader needed 2pt more (2026-12-16); Piazzolla's lowercase is
  14% taller, and the owner chose these from simulator screenshots on 2026-12-20.
  `ReadingFonts.bodySize` is 1em for a note's margins, indents and line spacing.
- **Lines.** Every serif line is 19/17 of its size (`AppFonts.serifLineHeight`), the
  line Newsreader gave 2pt larger, so a screen holds as many notes as it did.
  Piazzolla's own line is 1.42 em and is never used. Commissioner keeps its own line,
  1.22 em, close to SF's; the serif's would cut it to 1 em. A SwiftUI font is an
  `AppFont`, which sets its family's line with it, so a sans label inside a serif row
  keeps its own line, and the reverse. The reader's blocks set the serif's line
  themselves, and Courier Prime opts out with `.naturalLines()`. The editor and the
  title field set it in their paragraph style, and cut their caret to the line.
- **List bullets.** Piazzolla's own bullet is too small to show the accent colour, so
  the reader and the editor draw it larger and lower (`AppFonts.bulletFit`): a disc
  0.277 of the text's size across, centred 0.243 of it above the baseline, as
  Newsreader's was at 19. In the reader the marker takes no height, as the task box
  does, so a bullet row is as tall as its text. Numbers are the text's own size, lining
  and of one width.
- **Small text is `textSecondary`.** Text of 16pt or less never takes `textTertiary`,
  which is for disabled controls, icons and larger quiet text. Hints that can wrap use
  `hintStyle()`, which adds 3pt between lines.
- **Screens, not panels.** Sign in, unlock, setup, recovery and confirm screens sit on
  the page colour with 24pt margins. No bordered, tinted panel around them: that is the
  web's centred card on a wide window, and on a phone it reads as a box in a box. The
  leaf mark heads sign-in.
- **Choices are words.** A choice between two or three words (theme, text size, letter
  expiry) is words with the active one in `accentText` and underlined, as the tag
  filter is. No segmented control, no filled chip. `WordChoice` draws it, one word per
  line when the text is too large for a row.
- **Lists and settings.** Rows on the page colour, split by hairlines. No
  inset-grouped white boxes and no row fills. Section names are small and secondary.
- **Sheets.** The page colour, a Piazzolla title, Cancel and Done in Piazzolla. The
  confirming action is `accentText`; a destructive one is `destructive` text.
- **Buttons.** One filled CTA per screen, 8pt corner, the CTA tokens. A disabled CTA is
  the `bgTertiary` fill with a `textTertiary` label, never a faded label on green.
  No button fades its text when off; it turns `textTertiary`.
- **Cards.** The leaf corner is for note cards only, as on the web.
- **Icon buttons.** SF Symbols at one weight. On iOS 26 the system's glass circles in
  the bars stay: they are how iOS draws a bar button, and they take the accent tint.
- **Motion.** System transitions. A card scales to 0.98 while pressed. No bounce.
- **Dark.** No shadows, as on the web.

## Voice

Plain and direct. Describe the writing, the action, or the feature, and let the reader
decide how it feels. Short sentences. No metaphor, no slogans, no mood words such as
*quiet*, *calm* or *home*. Warmth comes from the design and from specific, believable
examples, not from adjectives. Placeholders and headings name the action: "Search notes",
"Start writing", "Write and edit notes without an account". Yidhan never shouts and never sells.

Sample and starter notes look like real work in progress: a draft, an outline,
revision notes. They do not end in a lesson, and they do not pretend to be someone's
private journal.

Some existing labels use softer names ("Faded notes" for trash, "Letting go" for
account deletion). Keep them consistent where they appear; do not add more.

Say what a control does in the reader's words, not the system's: "Stop sharing", not
"Revoke link"; "No matching notes", not "No thoughts found".

Note text on a card is never faded. A long preview ends on a full-contrast line with an
ellipsis.
