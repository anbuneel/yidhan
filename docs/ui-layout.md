# Yidhan UI Layout Reference

Detailed ASCII diagrams for UI components. Referenced from CLAUDE.md for detailed layout work.

## Landing Page (One Sheet)

The headline sits on the page. One leaf-corner sheet below it holds everything else at
reading width (`DECISIONS.md`, 2026-11-11, 2026-11-25).

**Desktop (>=1024px):**
```
+--------------------------------------------------------------------------+
| Yidhan                                               [theme] [Sign in]   |
|                                                                          |
|                 A calm, private place to write.                          |
|      Notes are encrypted on your device before they sync. Works          |
|                 offline. Free and open source.                           |
|                 [ Try writing ]  Browse sample notes ->                  |
|                  Free to use. No account needed to try.                  |
|      +--------------------------------------------------------------+    |
|      |  Opening draft                                               |    |
|      |  + Add tag                                        Just now   |    |
|      |  By nine, everyone in the building had received ...          |    |
|      |  He checked the empty mailbox again ...                      |    |
|      |  [Try starting with the knock. Explain the letter later.]|   |    |
|      |  ------------------------------------------------------      |    |
|      |  (Saved here)  Demo notes are ...  [Create an account ...]   |    |
|      |                                                              |    |
|      |  See what writing looks like in Yidhan.                      |    |
|      |  Open a sample note, edit it, or start your own.             |    |
|      |  | Why I still buy used books      -> /demo/n/starter-...    |    |
|      |  | Revision notes / Tuesday                                  |    |
|      |                                                              |    |
|      |  What stays out of the way.                                  |    |
|      |  Chapters | Search | Share as Letter | Phone and offline     |    |
|      |                                                              |    |
|      |  Your writing is private.                                    |    |
|      |  With an account, ... / When you sign up, ... / Export ...   |    |
|      |  How encryption works ->                                     |    |
|      |                                                              |    |
|      |  Common questions.                                           |    |
|      |  Browsers/install | Free/maintained | Import/export | Recov. |    |
|      |  ------------------------------------------------------      |    |
|      |  Start with one note.                      [ Try writing ]   |    |
|      +--------------------------------------------------------------+    |
|        Changelog . Roadmap . GitHub . Privacy . Terms . Support          |
+--------------------------------------------------------------------------+
```

**Mobile:** the same order. The sheet keeps a 16px gutter and starts inside the first
screen on both desktop (1280x800) and phone (390x844); below 768px the hero and closing
buttons span the width. A sample preview is one line with an ellipsis.

- The sheet's parts are separated by their headings and space. No divider and no
  ornament; the closing row has a hairline above it.
- The hero leads with private writing ("A calm, private place to write."), with
  "encrypted on your device" linking to `/security` and "Free and open source" linking
  to the LICENSE file on GitHub (in the `index.html` shell too). The passphrase,
  recovery key and visible metadata stay in the privacy section.
- The privacy section claims only what `/security` backs: titles and content
  encrypted on the device before they sync; dates, note sizes and tag names not
  encrypted; losing both passphrase and recovery key loses the notes. Its "How
  encryption works" link goes to `/security` (a plain click routes in-app). No absolute
  claim ("nobody", "not even us") and no audit claim until item 104 has a report.
- The draft at the top of the sheet is a static rendering of the real editor (title,
  tag row, body, saved chip) with the `starter-opening` note in it. No toolbar. An
  invisible overlay link covers the draft; clicking anywhere on it opens that same note
  in the practice space (`/demo/n/starter-opening`), caret at the end. It is a picture
  of the editor, not an imitation of one: there is no in-page textarea and nothing is
  written to `yidhan-demo-content` from here.
- Every "Try writing" (hero, closing line) routes to `/demo/new`, a blank note, at
  every width. The account comes from inside the practice space ("Create an account")
  or from the preview's "Create an account to keep and sync", which opens sign-up.
- "Browse sample notes" is a real link to `/demo`; a plain click is routed in-app,
  a modified click is left to the browser.
- The samples are the practice space starters minus the hero note. Each is a link to `/demo/n/<id>` with a 2px accent rule on its left, the title,
  and the first paragraph as a one-line plain-text preview. Opening a sample opens that
  existing note (restoring that one starter if deleted or missing from older storage,
  never duplicating an edited starter).
- Below the samples: "What stays out of the way." (chapters, search, Share as Letter,
  phone and offline) and "Common questions." (browsers/installing, free/maintained,
  importing/exporting, passphrase recovery).
- Before the bundle arrives, `index.html` carries a static copy of the first screen
  (the centred intro, the proof line and the top of the sheet with the draft) styled
  by an inline
  block that mirrors the landing CSS and both themes. `public/boot.js` runs first: it
  sets `data-theme` the way `useAppTheme` would, and hides the shell on any path but
  `/` or when a Supabase session key exists. React replaces the shell on mount.
- The six public pages (`/privacy`, `/terms`, `/support`, `/security`, `/changelog`,
  `/roadmap`) each have their own document, `dist/<page>.html`, built from the page
  component, with the page where the landing shell would be. Without JavaScript it
  shows in the OS theme, with plain links in the footer and no theme toggle or Sign
  in. With JavaScript, boot.js hides it and the app renders the page as usual. Every
  other path serves `index.html`.
- No scroll cue, no scroll-reveal observer, no lock illustration. The hero has one
  entrance fade and the caret blinks; both stop under `prefers-reduced-motion`.

## Auth Modal (OAuth-First Layout)

```
┌─────────────────────────────────────┐
│               Yidhan                │
│           Welcome back              │
│                                     │
│  ┌─────────────┐ ┌─────────────┐    │
│  │   Google    │ │   GitHub    │    │  ← OAuth buttons FIRST
│  └─────────────┘ └─────────────┘    │
│                                     │
│  ──── or continue with email ────   │
│                                     │
│  Email                              │
│  ┌─────────────────────────────┐    │
│  │                             │    │
│  └─────────────────────────────┘    │
│                                     │
│  Password                           │
│  ┌─────────────────────────────┐    │
│  │                             │    │  ← Forgot password? (login only)
│  └─────────────────────────────┘    │
│                                     │
│  ┌─────────────────────────────┐    │
│  │         Sign in             │    │
│  └─────────────────────────────┘    │
│                                     │
│  Don't have an account? Sign up     │
└─────────────────────────────────────┘
```

- OAuth buttons appear first (faster signup path)
- "or continue with email" divider below OAuth
- Email form is secondary option
- Applies to login and signup modes only
- Forgot password and reset password modes show email form only

## HeaderShell (Consistent Three-Zone Layout)

All pages use `HeaderShell` component for pixel-perfect header consistency:
```
[Yidhan]        [    Center Content    ]        [☀] [JD]
  ↑                      ↑                         ↑
 Logo              Page-specific             Theme + Avatar
(fixed)             (flexible)               (fixed position)
```

**Library Header (Desktop):**
```
[Yidhan]   [  Search...  ⌘K  ] [+ New note]   [☀] [JD ↓]
                                                    │
                                          ┌─────────┴─────────┐
                                          │ ⚙ Settings        │
                                          │───────────────────│
                                          │ ↑ Export (JSON)   │
                                          │ ↑ Export (MD)     │
                                          │ ↓ Import notes    │
                                          │ ⏱ Faded notes     │
                                          │───────────────────│
                                          │ → Sign out        │
                                          └───────────────────┘
```

**Library Header (Mobile - Two Rows):**
```
Row 1: [Yidhan]                    [+] [☀] [JD]
Row 2: [         Search...          ]
```
- New note button moved to Row 1 for quick access
- Search bar gets full width on Row 2

**Practice Space Header:** the same shell, with a "Practice space" label beside the
logo and Sign in on the right. Row 1 is fuller, so search joins it only from 1024px
(`centerInlineFrom="lg"`); below that it has Row 2 to itself. One account invitation
shows at a time: the ribbon while it is up; once it is dismissed and there is practice
work to keep, the header's "Create an account" link from 768px, or the line under the
tag row below 768px. `e2e/practice-header-layout.spec.ts` checks that no two header
controls overlap from 639px to 1280px.

**Editor Header (Desktop):**
```
[Yidhan  ← Notes / Note Title]        [Saving.../Saved ✓] [+] [⇪ ▾] | [☀] [JD]
     ↑                                          ↑
 Left Zone                                Right Actions
(logo + Notes + breadcrumb)       (save status + New note + Note actions)
```

"← Notes" is the named way back. It runs the same save-then-leave path as the logo and
the footer's "Return to notes": a failed save keeps the note open with its words, Retry
and Copy. Delete is the last item in the Note actions menu, after a divider, so the
way out is more visible than the destructive action.

The title is 2.25rem. Past 60 characters it steps down to 1.75rem, the body H2 size, so
a 120-character title fits in two lines on a wide screen. While the writer is not in it,
the title rests at two lines and the end of the second line fades; focusing it shows
every line. `src/utils/titleFit.ts` owns both rules.

The sheet is at least about 60% of the screen tall and grows with the note. The note
body carries that minimum height, so a click on the blank part of the sheet lands in
the note.

The `/ Note Title` half of the breadcrumb appears only once the editable title has
scrolled under the header — it is a scroll-to-top button, so it says nothing while the
title it scrolls to is on screen. Below 640px it never appears: the header is already
Notes, save status, Note actions, theme and avatar, and WhisperBack covers scrolling
back.
Both conditions — scrolled past, wide enough — are decided in one expression in
`Editor.tsx` rather than half of it in a `sm:` class.

**Editor Header (Mobile):**
```
Row 1: [← Notes]                        [Saving...] [⇪] [☀] [JD]
```
Below 640px the logo is hidden and "← Notes" takes its place: the row cannot hold both
beside the save status.

**Landing/Public Pages:**
```
[Yidhan]                                         [☀] [Sign in]
```

**HeaderShell Props by Page:**

| Page | Left Content | Center Content | Right Actions | Menu Sections |
|------|--------------|----------------|---------------|---------------|
| Library | - (default logo) | Search bar | New note button | Export, Import, Faded notes |
| Editor | Logo (from 640px) + Notes + Breadcrumb | - | Save status + New note (from 640px) + Note actions (Delete is its last item) | - |
| Landing | - (default logo) | - | - | - |
| Changelog | - (default logo) | - | - | - |
| Roadmap | - (default logo) | - | - | - |

## Editor Chrome

- **Toolbar** — `EditorToolbar.tsx`, with `variant: 'inline' | 'bottom' | 'sidebar'`.
  The row lives in `src/editor/toolbarCommands.ts`. Every variant shows the same row at
  every width: Bold, Italic, H1, Bullet list, Link, then focus mode and ⋯. The phone
  bar also shows Undo and Redo, as icons; under 380px CSS hides them from the bar and
  the phone bar's ⋯ shows them instead.
- **⋯ menu** — lists only the commands not in that toolbar's row, under five headings:

  | Heading | Commands |
  |---------|----------|
  | Text | Underline, Strikethrough, Inline code, Highlight |
  | Blocks | Paragraph, Heading 2, Heading 3, Numbered list, Task list, Quote, Code block, Align center |
  | Insert | Divider |
  | Edit | Undo, Redo (not on the phone bar from 380px, where they are in the row) |
  | View | Find and replace |

  Focus mode is not in ⋯; it has its own button. Every command is reachable from the
  row plus ⋯ (`DECISIONS.md`, 2026-11-26). Align center is a toggle: on centred text it
  removes the alignment. Left, right and justify have no menu item; their shortcuts
  (below) still work and old notes keep their alignment.
- **Toolbar look** — the inline toolbar has no box: no fill, border or shadow, on the
  page itself, with focus mode and ⋯ at the right edge. The phone bar and the sidebar
  rail are the sheet's material (card colour, hairline, soft shadow); the phone bar
  stays centred. The sidebar sits clear of the sheet, and fades to 30% while the
  writer types in the body or the title; pointer movement, a selection, a shortcut,
  hover or focus bring it back. Labels are serif glyphs at 15px or 13px, weight 500.
  Bullet list, Link, Undo, Redo and focus mode use drawn icons.
- **One toolbar at a time.** Below 768px the bottom toolbar, in the thumb zone. From
  768px to 1099px the inline toolbar under the title. From 1100px the vertical sidebar
  (`EditorSidebar.tsx`) alone, in the left margin; CSS hides the inline toolbar
  wherever the sidebar renders (`DECISIONS.md`, 2026-09-10). Touch devices
  (`useMobileDetect`) never render the sidebar and keep the inline toolbar from 768px
  up.
- **Writing details** — `EditorMetrics.tsx`, the lines icon before the date in the
  metadata row. Hover or focus shows words, sentences, characters and reading time; on
  mobile a tap toggles it. With text selected, each count reads against the note's
  ("12 of 340 words") and the reading time is the selection's.
- **Focus mode** — `focus-mode-active` on the scroll container fades descendant
  `.focus-mode-target` elements. The sheet loses its edges and fills the window, whatever
  the Page width. While the caret is in the body, every block but the current one is at
  35% (`src/editor/CurrentBlock.ts`).
- **Printing** — the browser's Print, or Note actions → Print or save as PDF, prints the
  title and the body only, in black on white in either theme. The `@media print` block in
  `index.css` lists what stays. The Android app has no menu item.
- **New note** — a + icon in the header from 640px, and a "New note" text button
  beside "Return to notes" in the footer at every width (the phone header has no room
  beside the save status). Both run the `Ctrl + Alt + N` path: save, then start a new
  note. A failed save keeps the note open with its words, Retry and Copy. The practice
  space has neither.
- **Page width** — Settings → Editor → Page width: Default (the 900px sheet) or Wide
  (1200px). `src/editor/editorWidth.ts` sets `data-editor-width` on `<html>` before
  the first render, and CSS turns it into `--editor-measure`. From 1100px a wide sheet
  stops short of the sidebar rail's margin. Below 900px the sheet fills the screen
  either way. The landing page, public pages and shared notes never read it.
- **Spellcheck** — the note body has `spellcheck="true"` and `lang` set to the
  browser's language (English if it names none). Right-click shows the browser's
  suggestions. No dictionary ships and nothing is checked over the network.

## Saving

- Autosave debounces at 800ms.
- A local checkpoint runs every 10 seconds, independently of the debounce, so a tab that
  dies mid-sentence loses at most that interval.
- "Saved here" means the local write landed. "Synced" is only shown once the server
  confirms a matching content hash.
- A failed save keeps the draft on screen with Retry and Copy, rather than discarding it.

## Opening a note

A note opens with the caret in the body, a blank note included; the title is optional.
A note with content opens with the caret where it was left, or at the end. Coming back
from a note opened from a card puts keyboard focus on that card (the nearest card if it
is gone), without moving the restored scroll position. It does nothing after creating a
note, on first load, or behind a dialog.

## Empty search

A search with no results shows "No matching notes" and a "Clear search" action, which
empties the query and focuses the search box. With a tag filter on it adds a line naming
the scope ("Nothing in Journal matches “sundial”.") and "Search all notes", which drops
the filter and keeps the query. Both are accent text, not filled buttons. A screen
reader hears the result count once typing stops ("3 notes match"), and "No matching
notes." for none. The library-empty state ("Your notes await") is separate.

## Quick capture

- `/n/new` creates a note and opens it with the cursor in the body, then replaces
  itself with `/n/<id>`, so a reload or Back never creates a second one. Signed out it
  shows the landing page with sign-in open; locked, the unlock screen. The note is
  created after that step. A failed create returns to the library with an error.
- The installed PWA lists a "New note" shortcut (long-press or right-click the icon)
  that opens `/n/new`.

## Keyboard Shortcuts

| Shortcut | Action | Context |
|----------|--------|---------|
| `N` | Create new note | Library, not while typing in a field |
| `Cmd/Ctrl + N` | Create new note | Library, installed app (a browser tab keeps it for a new window) |
| `Ctrl + Alt + N` (Mac: `Cmd + Option + N`), or `Cmd/Ctrl + N` in the installed app | Save, then start a new note | Editor, from the title or body; not from another field or behind a dialog. A failed save keeps the note open |
| `Cmd/Ctrl + K` | Focus search | Library |
| `Cmd/Ctrl + K` | Insert or edit a link | Editor, cursor in the note |
| `Cmd/Ctrl + K` | Focus search | Editor, cursor elsewhere |
| `Cmd/Ctrl + Shift + K` | Search all notes | Editor |
| `Cmd/Ctrl + F` | Find in this note | Editor |
| `Enter` | Move from the title to the start of the body | Editor, in the title |
| `ArrowUp` | Move from the body to the end of the title | Editor, on the first line of the body, with no selection |
| `Escape` | Close find, then exit focus mode, then save and go back | Editor, from the note body too; not behind a dialog or menu. In the slash menu it closes the menu first |
| `Cmd/Ctrl + Shift + F` | Toggle focus mode | Editor |
| `Cmd/Ctrl + Shift + C` | Copy note to clipboard | Editor |
| `Cmd/Ctrl + B` | Bold | Editor |
| `Cmd/Ctrl + I` | Italic | Editor |
| `Cmd/Ctrl + U` | Underline | Editor |
| `Cmd/Ctrl + E` | Inline code | Editor |
| `Cmd/Ctrl + Shift + L` / `E` / `R` / `J` | Align left, center, right, justify | Editor |

## Slash Commands (type `/` in editor)

| Command | Inserts |
|---------|---------|
| `/h1`, `/h2`, `/h3` | Section headings (large, medium, small) |
| `/bullet` | Bullet point list |
| `/numbered` | Numbered list |
| `/todo` | Task checklist with checkboxes |
| `/quote` | Block quote |
| `/code` | Code block |
| `/highlight` | Highlighted text |
| `/divider` | Horizontal line |
| `/date` | Current date (e.g., "Dec 16, 2024"). Slash menu only |
| `/now` | Date and time (e.g., "Dec 16, 2024 at 3:30 PM"). Slash menu only |

The slash menu also offers the other formatting commands, Align center, Find and
replace and focus mode. It leaves out Undo and Redo: typing the slash is itself the
newest change.

## Settings → Editor

Saved per device (localStorage), applied before the first render.

- **Writing font** — Newsreader (default), Literata or Courier Prime, for the note body
  only (`src/editor/writingFont.ts`).
- **Text size** — Small, Default, Large (0.9×, 1×, 1.15×). Scales the editor body,
  its headings and quotes, and note card previews, through `--reading-scale`
  (`src/editor/textSize.ts`). The landing page, public pages and shared notes do not
  change.
- **Smart typography** — curly quotes, dashes and ellipses as you type. On by default.

## Note actions menu

The share icon in the editor header is "Note actions". In order: Share as letter
(signed in, sharing on), Copy as text, Copy with formatting, Print or save as PDF (not on
Android), Download (.md) with the
line "Exported files are not encrypted." under it, then a divider and Delete note.
The profile menu carries the same line under Export (JSON) and Export (Markdown). It is
supporting text, not a menu item: arrow keys skip it and the export items point to it
with `aria-describedby`. A full-library JSON export stays in the header menu.

## Tag Filter Bar (below header)

**Desktop (2 rows collapsed, expandable):**
```
All notes  |  Tag 1 ✏   Tag 2 ✏   Tag 3 ✏   Tag 4 ✏   Tag 5 ✏
              Tag 6 ✏   Tag 7 ✏   + Tag   +3 ▼
                                          ↑ Expand button (if >2 rows)
```

**Mobile (all tags visible, wrapped):**
```
All notes  |  Tag 1   Tag 2
              Tag 3   Tag 4   + Tag
```
- Tags are plain words, not chips: no border or fill (`DESIGN.md`, Tags). The active
  filter is the only coloured item, underlined
- Mobile shows all tags in wrapping layout (no collapse)
- Desktop shows 2 rows by default with expand/collapse if more tags exist
- Edit button appears on hover (desktop only)

## Arrange Row (above the chapters)

Right-aligned inside the scrolling library, above the first chapter. It scrolls away
with the notes rather than following the reader down the page.

```
     Chapters by [Edited] [Written]   Notes by [Edited] [Written] [Title]   View [Cards] [List]
```

- **Chapters by** — which timestamp decides a note's chapter. `Edited` is the default;
  `Written` means an edit does not move a note out of the chapter its writing date
  earned.
- **Notes by** — the order within a chapter.
- Pinned notes are unaffected by the basis; they stay in Pinned under either choice.
- **View** — cards (the default) or a list, one line per note. Display only: chapters,
  order and the Pinned chapter do not change. There is no keyboard shortcut for it.
- All three choices are remembered per user, per device. A stored value that is not
  recognised falls back to the default.
- The Practice Space shows only View, remembered for the browser.
- Hidden on the empty library, on a search that found nothing, and while the library is
  still loading — there is nothing to arrange.

## List Row (View: List)

```
│ Note title            One line of preview, ending in an…     tag +2     2 hours ago  [📌][🗑] │
├──────────────────────────────────────────────────────────────────────────────────────────────┤
```

- One note per row, inside the same chapters as the cards. Rows are split by a hairline.
  No card fill, shadow or leaf corner.
- Wide: title (26%, serif, 16px), one line of plain preview, one tag name then `+N`,
  the date in italic, then pin and delete.
- Under 700px: title and date on line one, the preview on line two, pin and delete on
  the right. Tags are hidden.
- An untitled note shows its first line, as a card does. A pinned row shows the marigold
  bookmark.
- Pin and delete are hidden until the row is hovered or focused. On touch they are
  always shown, at full opacity. Rows have no swipe to pin.
- Opening, pinning, deleting, search highlighting, J/K and arrow keys, and focus return
  all work as they do on cards, under the same accessible names.
- A locked note is a row with a lock icon and "Try again". It has no open button.
- Rows render 20 at a time (cards render 6). Switching view does not replay the entrance
  animation.

## Search Operators (library search box)

Free-text words are ANDed. A quoted phrase is matched whole. Operators combine with each
other and with free text.

| Operator | Meaning |
|---|---|
| `word another` | Both words must appear, in title or content |
| `"exact phrase"` | The phrase, matched whole |
| `tag:journal` | Has that tag. Case-insensitive |
| `is:pinned` | Pinned notes only |
| `before:2026-03` | Edited on or before that date. Day or month precision |
| `after:2026-03-01` | Edited on or after that date |

- Dates compare `updatedAt` against the reader's local calendar, and both bounds are
  inclusive.
- An operator inside quotes is literal text: `"tag:journal"` searches for that string.
- An empty `tag:` or an unparseable date is ignored rather than shown as an error.
- Locked notes stay visible with no query, but cannot match free text — there is nothing
  decrypted to match against.

The `?` modal lists these under Library.

### Results

- A free-text search replaces the temporal chapters with **one ranked section**. Title
  matches rank above content-only matches; relevance orders each tier.
- An operator-only query — `is:pinned`, `tag:journal` with no words — keeps the normal
  chapter arrangement. There is nothing to rank by.
- Keyboard navigation follows the order the cards are in, so ranked results and arrow
  keys agree.

## Note Card

```
┌─────────────────────────────────┐
│ Note Title                  [📌]│  ← Pin button (top-right, appears on hover)
│                                 │
│ Rich content preview with       │
│ formatting, ending in an…       │
│                                 │
│ tag · tag      Just now    [🗑] │  ← Delete button (appears on hover)
└─────────────────────────────────┘

Card design: Compact "editorial index card" style
- Padding: 24px sides, 20px bottom (p-6 pb-5)
- Title: 1.25rem serif font
- Preview: five lines at most, ending on a full-contrast line with an ellipsis. No fade
- A note with no title shows the first line of its body as the card title, and the
  preview starts at the second line. Display only: nothing is written to the note. A
  note with no title and no body shows "Untitled"
- Grid: Masonry-style (items-start) - cards size to content

Pinned notes:
- The pin button shows a bare marigold bookmark, 13×17px, always visible. This is a
  trial (`DESIGN.md`, Logo; `DECISIONS.md`, 2026-12-12)
- On touch, the unpinned pin and the delete icon show at full opacity in
  `--color-input-border` (3:1 or better on the card), not faded
- Sorted to appear first in the library
```

## Temporal Chapters (Note Organization)

```
┌─────────────────────────────────────────────────────────────┐
│ ▼ Today                                            2 notes  │
├─────────────────────────────────────────────────────────────┤
│  ┌─────────────┐  ┌─────────────┐                          │
│  │ Note Card   │  │ Note Card   │                          │
│  └─────────────┘  └─────────────┘                          │
├─────────────────────────────────────────────────────────────┤
│ ▶ This week                                        5 notes  │
│   Note A · Note B · Note C ...                              │
├─────────────────────────────────────────────────────────────┤
│ ▶ This month                                       8 notes  │
│   Note X · Note Y · Note Z ...                              │
└─────────────────────────────────────────────────────────────┘
```
- Notes automatically grouped by time (Pinned, This week, Last week, This month, Earlier, Archive)
- Empty chapters are not rendered ("Honest Presence" pattern)
- Collapsed state shows first 3 note titles as preview
- Each chapter has its own masonry grid
- Pinned uses the same masonry grid and full cards as every other chapter, at every
  pin count. On a phone a pinned card keeps its Unpin button.
- A chapter with one or two cards caps its columns to the card count and centres the
  group

## Faded notes view

```
┌─────────────────────────────────────────────────────────────┐
│ [Yidhan]                          [Release all] | [☀] [JD] │
├─────────────────────────────────────────────────────────────┤
│ Faded notes                                                 │
│ Notes rest here before releasing.                           │
│                                                             │
│  ┌─────────────────────────────────────────────────────┐   │
│  │ Note Title                                          │   │
│  │ Resting quietly · Releasing in 27 days              │   │
│  │ [Restore] [Release]                                 │   │
│  └─────────────────────────────────────────────────────┘   │
└─────────────────────────────────────────────────────────────┘
```
- Uses HeaderShell for consistent header (clickable logo, theme toggle, avatar)
- Accessed via "Faded notes" in profile menu (shows badge count)
- Cards show organic time phrases and days until release
- Restore returns note to library
- "Release" permanently removes note
- "Release all" permanently deletes all faded notes

## Footer (Library & Landing Page)

```
              Changelog  ·  Roadmap  ·  GitHub
```
- Subtle links at bottom of page
- Text: 12px, tertiary color
- Accent color on hover
- Public pages accessible without login

## Changelog Page

```
┌─────────────────────────────────────────────────────────────┐
│ ← Back                                                      │
├─────────────────────────────────────────────────────────────┤
│                      What's new                             │
│                                                             │
│  ┌───────────────────────────────────────────────────────┐  │
│  │ v1.3.0                               Dec 18, 2024     │  │
│  │ ✦ Feature: Public changelog and roadmap pages        │  │
│  │ ↑ Improvement: Enhanced descriptions                  │  │
│  │ ✓ Fix: Bug fixes                                      │  │
│  └───────────────────────────────────────────────────────┘  │
│                                                             │
│              Changelog  ·  Roadmap  ·  GitHub               │
└─────────────────────────────────────────────────────────────┘
```
- Change icons: ✦ (feature), ↑ (improvement), ✓ (fix)
- Data stored in `src/data/changelog.ts`

## Roadmap Page

```
┌─────────────────────────────────────────────────────────────┐
│ ← Back                                                      │
├─────────────────────────────────────────────────────────────┤
│                       Roadmap                               │
│       What we're building and exploring next                │
│                                                             │
│  Coming soon ─────────────────────────────────────────────  │
│  ┌───────────────────────────────────────────────────────┐  │
│  │ Feature title                         [Coming soon]   │  │
│  │ Description of the feature                            │  │
│  └───────────────────────────────────────────────────────┘  │
│                                                             │
│              Changelog  ·  Roadmap  ·  GitHub               │
└─────────────────────────────────────────────────────────────┘
```
- Status badges: In progress (gold), Coming soon (terracotta), Exploring (stone)
- Data stored in `src/data/roadmap.ts`
