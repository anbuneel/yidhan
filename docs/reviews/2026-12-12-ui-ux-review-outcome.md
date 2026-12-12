# UI/UX design review, 12 December 2026: what was decided

The review is `2026-12-12-ui-ux-review.md`, by GPT-Astra. The owner went through it on
2026-12-12, one finding at a time. This file records each finding and the decision.
`DECISIONS.md` (2026-12-12) holds the reasoning for the ones that changed the product.

## Accepted

| Finding | What was built |
|---|---|
| Search covers the header at tablet widths | The Practice Space search has its own row below 1024px |
| Account prompts repeat | One invitation at a time |
| Delete is more visible than the way back | "Notes" in the editor header; Delete is the last item in the menu, renamed "Note actions" |
| Touch icons at 1.81:1 | Full opacity in the input border colour, 3.6:1 |
| The landing sample looks editable but opens a blank note | The sample opens that note (trial) |
| "Your password signs you in" | "Your account signs you in" |
| A single pinned note wastes its row | Pinned notes are full cards. The review's wide spread was not taken |
| Previews fade into the card | Five lines, ending with an ellipsis |
| Empty search has no way out | "No matching notes", "Clear search", "Search all notes" |
| Return to the same place | Search and scroll already survived. Focus now returns to the card |
| Body-first capture | The caret starts in the body; an untitled card shows its first line |
| Share wording | Plain words; "Stop sharing" for "Revoke" |
| Label readable exports | "Exported files are not encrypted." in both export menus |
| Announce the result count | Read once to a screen reader after typing stops |
| Shorten the Practice Space intro | The pinned welcome starter is gone for new visitors |
| Folio (rows like a table of contents) | An optional list view, `View [Cards] [List]` in the Arrange row; cards stay the default |
| Carry the decisions to iOS | A section in the iOS plan |

The bare marigold pin came from the Folio prototype, not from a finding. It is a trial.

## Rejected

| Finding | Why |
|---|---|
| "Unencrypted" beside "Try writing" | It is said once under the sample and again in the practice editor. The 2026-09-10 decision chose not to hedge the privacy promise three times |
| Rename "Try writing" to "Start a blank note" | The buttons already do what they say |
| "2 blocked" becomes "2 changes haven't synced" | The label already reads "2 changes blocked: reason". Pending changes also have not synced, so the new words would blur two states |
| Nightfall (a date rail, an editor with no sheet) | Chapters already group notes by time, and `DESIGN.md` puts solid sheets on the page |
| Herbarium (a botanical drawing) | `DESIGN.md`: there are no ornaments |
| A large page title on the library | It adds an element that says nothing new and pushes the notes down |
| Rows as the only library layout | Cards stay the default |
| A six-person usability study | No cohort yet (roadmap item 87) |
| The scores | Eight opinions averaged; nothing to act on |

## Deferred or not now

| Finding | Where it stands |
|---|---|
| The title stays anchored as a note opens | Not now. The owner passed on a prototype this round |
| 44px targets in the phone toolbar | Already roadmap item 107 |
| Real-phone checks: keyboard, safe areas, rotation | Not done this round |

## Already true when the review was written

- Setup has three steps and makes the writer confirm the recovery key.
- The note title is out of the share link by default.
- Search and scroll position survive opening a note and coming back.

## Not verified

No signed-in flow from this review was run in a browser: there are no test credentials on
the machine that did the work. The signed-in Playwright specs run in CI.
