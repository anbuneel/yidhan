# Yidhan — UI/UX design review

12 December 2026 · Web app 3.15.0 · [Reviewed source](https://github.com/anbuneel/yidhan/tree/3850dd45eb8c9ce73b7a8de28e468891defcfd8c)

- [Full review with screenshots, design studies and acceptance tests](2026-12-12-ui-ux-review.pdf) (14 pages)
- [Interactive comparison of all three concepts](2026-12-12-ui-ux-studio.html) (download and open in a browser)

The comparison runs offline. Use sample text only. You can switch designs, filter,
search, open a note and type. Reloading discards your edits.

**Yidhan has the foundations of an award-winning writing app.** Its typography,
understated green palette, distinctive leaf-shaped surfaces and emphasis on
privacy give it a genuine identity.

The biggest opportunity is to bring the same level of refinement to discovering,
organizing and returning to notes that already exists in the writing experience.

## 1. Current design assessment

| Area | Rating | Main opportunity |
| --- | ---: | --- |
| Brand identity | 8.5/10 | Make the visual language more recognizable |
| Typography | 9/10 | Refine hierarchy and secondary text |
| Writing experience | 8.5/10 | Simplify navigation and controls |
| Note library | 6.5/10 | Improve composition and information hierarchy |
| Landing page | 7.5/10 | Make the interactive preview more intuitive |
| Mobile experience | 7/10 | Improve touch targets and responsive layouts |
| Accessibility | 7/10 | Strengthen contrast and control visibility |
| Privacy communication | 8/10 | Clarify storage and encryption states |

**Overall design assessment — 7.8/10.** These ratings are qualitative design
judgments. The overall score is the average of the eight ratings, rounded to
one decimal place.

## 2. The most important improvements

| Priority | Finding | Recommendation |
| --- | --- | --- |
| High | Search overlaps other controls at tablet widths | Introduce a responsive two-row header |
| High | Delete is more immediately visible than returning to notes | Add a persistent, explicit Notes action |
| High | Some mobile icons have approximately 1.81 to 1 contrast | Increase contrast to at least 3 to 1 |
| High | The landing preview looks editable but opens a blank draft | Let visitors edit the displayed sample directly |
| Medium | A single pinned note occupies an entire row with substantial unused space | Redesign the pinned section |
| Medium | Account creation prompts repeat | Consolidate them into one contextual invitation |
| Medium | Card previews fade into illegibility | Use deliberate, readable truncation |
| Medium | Empty search results offer little recovery guidance | Add contextual clearing and filtering actions |

## 3. Three new design directions

### 01 — Folio · Recommended

*An intimate, beautifully typeset personal publication.*

- A prominent pinned note presented like an opening spread.
- A compact, editorial table of contents for remaining notes.
- Generous whitespace and carefully aligned typography.
- A subtle transition from the note title into the writing surface.

**Best for** everyday writing, effortless retrieval and a timeless premium feel.

Test whether readers can find and reopen a note faster without losing their place.

### 02 — Nightfall

*A private journal organized around the passage of time.*

- A deep botanical green reading environment.
- Large italic dates and a delicate chronological line.
- Notes presented as entries in a continuous personal history.
- A distraction-free editor that visually dissolves into its surroundings.

**Best for** reflective writers, journaling and evening writing sessions.

Test whether readers can find a passage when they remember the words but forget the date.

### 03 — Herbarium

*A collection of personal thoughts, like loose pages in a botanical notebook.*

- Fine botanical line illustrations.
- Asymmetric, paper-inspired note cards.
- Natural variations in composition.
- A stronger expression of Yidhan’s existing leaf identity.

**Best for** emotional differentiation, brand recognition and visual storytelling.

Test whether the illustration makes Yidhan recognizable while keeping the writing prominent.

See pages 9–11 of the [full review](2026-12-12-ui-ux-review.pdf) or
[try all three concepts](2026-12-12-ui-ux-studio.html).

## 4. What could make Yidhan exceptional

Concentrate on five signature experiences.

1. **The first word** — Let someone begin writing immediately, without needing a title or account.
2. **The opening transition** — Let a note’s title remain visually anchored as its writing surface opens.
3. **The writing atmosphere** — Preserve the beautiful serif typography, subtle paper texture and restrained warmth.
4. **Quiet reassurance** — Communicate saving, synchronization and encryption clearly without interrupting writing.
5. **The return** — Bring writers back to exactly where they left their library.

## Recommendation

Build **Folio** as the primary library direction, explore **Nightfall** for dark
mode and reserve **Herbarium**’s botanical illustrations for occasional brand
moments. Yidhan’s strongest competitive advantage is the combination of
**beauty, privacy and restraint**. Protect those qualities throughout the redesign.

These are proposals. [DESIGN.md](../../DESIGN.md) remains the design reference.

## Implementation and validation notes

### Fix first

| Area | Finding | Suggested change and check |
| --- | --- | --- |
| Responsive header | Search covered parts of Practice space and New note at 768 px. After a draft was saved, the extra account action still overlapped search at 950 px. | Keep one account invitation. Move search to a second row when space runs out. Check both states at 639, 640, 767, 768, 850, 950 and 1024 px. |
| First visit | The sample looks editable but opens a blank draft. The encryption claim is more prominent than the demo exception. | Open the displayed sample when tapped. Offer a separate blank note action. Explain beside it that practice notes stay in this browser, unencrypted. |
| Editor navigation | Delete stays visible while the explicit return link sits below the sheet. | Keep a named Notes action within reach. Move Delete into More. Test leaving a long note and a failed save. Keep unsaved words visible with Retry and Copy. |
| Touch controls | At 40% opacity, the tertiary icon color gives about 1.81 to 1 contrast on white. | Bring the pin and delete icons to at least 3 to 1 against their surfaces. Check both themes and visible keyboard focus. |

### Improve next

- End excerpts with a readable ellipsis. Test zero, one and many pins.
- Offer Clear search beside an empty result. Preserve the query, scroll position
  and focus when a writer returns from a note.
- Distinguish local saves, confirmed sync and blocked changes. Explain who can
  read a shared link and what happens when it expires or is revoked.
- Test body-first capture with an optional title. Check the last line above the
  phone keyboard and make every swipe action available another way.

## How this affects iOS

Start the data and compatibility work in the [SwiftUI plan](../plans/2026-12-11-ios-swiftui-app-plan.md)
while testing the library and editor on the web. Before building both sets of
screens, agree on typography, colors, note hierarchy, capture, navigation and
the meaning of each save state. Use native navigation, Dynamic Type, keyboard
controls and sharing on iPhone. Landing page polish and decorative motion can wait.

## Evidence and limits

The review covered the live landing page, practice library and sample editor.
Local Chromium tests sampled widths from 320 to 1440 CSS pixels, both themes,
new and long drafts, search, Escape, the sign-in dialog and the export menu.
Axe reported no violations across seven sampled states. It missed the header
overlap. Manual checks remain necessary.

Signed-in flows, recovery, sync and sharing were reviewed in source only.
Real devices, assistive technology and usability sessions with writers still
need testing. The targets in the PDF are proposed checks.
