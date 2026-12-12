# Yidhan UI and UX review

12 December 2026 · Web app 3.15.0 · [Reviewed source](https://github.com/anbuneel/yidhan/tree/3850dd45eb8c9ce73b7a8de28e468891defcfd8c)

- [Full review with screenshots, design studies and acceptance tests](2026-12-12-ui-ux-review.pdf) (14 pages)
- [Interactive comparison of all three concepts](2026-12-12-ui-ux-studio.html) (download and open in a browser)

The comparison runs offline. Use sample text only. You can switch designs, filter,
search, open a note and type. Reloading discards your edits.

## Recommendation

Keep the editor’s Newsreader typography, leaf corners, green palette and restrained
use of marigold. Give the library the same care. Test **Folio** first. One pinned
note currently occupies a whole row while showing very little of the writing.
Folio uses that space for a readable excerpt and makes the other notes easier to scan.

These are proposals. [DESIGN.md](../../DESIGN.md) remains the design reference.

## Fix first

| Area | Finding | Suggested change and check |
| --- | --- | --- |
| Responsive header | Search covered parts of Practice space and New note at 768 px. After a draft was saved, the extra account action still overlapped search at 950 px. | Keep one account invitation. Move search to a second row when space runs out. Check both states at 639, 640, 767, 768, 850, 950 and 1024 px. |
| First visit | The sample looks editable but opens a blank draft. The encryption claim is more prominent than the demo exception. | Open the displayed sample when tapped. Offer a separate blank note action. Explain beside it that practice notes stay in this browser, unencrypted. |
| Editor navigation | Delete stays visible while the explicit return link sits below the sheet. | Keep a named Notes action within reach. Move Delete into More. Test leaving a long note and a failed save. Keep unsaved words visible with Retry and Copy. |
| Touch controls | At 40% opacity, the tertiary icon color gives about 1.81 to 1 contrast on white. | Bring the pin and delete icons to at least 3 to 1 against their surfaces. Check both themes and visible keyboard focus. |

## Improve next

- End excerpts with a readable ellipsis. Test zero, one and many pins.
- Offer Clear search beside an empty result. Preserve the query, scroll position
  and focus when a writer returns from a note.
- Distinguish local saves, confirmed sync and blocked changes. Explain who can
  read a shared link and what happens when it expires or is revoked.
- Test body-first capture with an optional title. Check the last line above the
  phone keyboard and make every swipe action available another way.

## Three design studies

| Concept | Design | What to test |
| --- | --- | --- |
| Folio | A featured pin and compact table of contents | Can readers find and reopen a note faster without losing their place? |
| Nightfall | A dated timeline and a dark reading surface | Can readers find a passage when they remember the words but forget the date? |
| Herbarium | Loose sheets with a botanical drawing in the margin | Does the illustration make Yidhan recognizable while keeping the writing prominent? |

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
