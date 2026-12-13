# 167-1 TextKit 2 spike: results

Run on 2026-12-13, Xcode 27.2, iOS 27.2 simulator (iPhone 17). Hand-written samples
only; no real note content.

## Verdict

**iOS 27.2: go, with five named workarounds** (below).

**iOS 17 was not run.** No iOS 17 simulator runtime is installed on this Mac. Xcode 27.2
supports iOS 17 simulators, but iOS 17.0 (7.56 GB) and 17.4 (7.23 GB) would have to be
downloaded, and the owner chose to skip the download. Nothing here shows that iOS 17
works.

**Minimum iOS: not fixed, not tested.** From the SDK alone, 17.0 is possible (see
"Minimum iOS from documentation"). The plan's "17, provisional" stays provisional until
the behaviours listed there run on an iOS 17 runtime or device.

## How it was checked

- **Model:** `swift test` in `SpikeModel/` (macOS). Stored HTML in, parse, serialize,
  compare UTF-8 bytes; then through the attributed string and back.
- **Hosted:** XCTest inside the app. A real `UITextView`, built on an explicit TextKit 2
  stack, in the key window and focused. Keys go through the delegate and then
  `insertText` / `deleteBackward`, the path the keyboard takes. Markers and caret
  positions are read from TextKit 2 layout fragments. Every test's teardown asserts the
  view is still on TextKit 2.
- **Keyboard:** XCUITest typing through the simulator's software keyboard.
- **OBSERVED:** recorded in the test log, not asserted.
- **Device:** needs a real iPhone. Not done; it is the owner's step.

## Results (iOS 27.2 simulator)

| Behaviour | Result | How checked |
|---|---|---|
| 19 editable samples round-trip byte-identical (paragraphs, empty paragraphs, `<br>`, trailing `<br>`, h1–h3, ending in a heading, bullet and ordered lists, empty item, adjacent lists, `<br>` in an item, bold, italic, overlapping marks, marked break, entities, Unicode, `<p></p>`, empty string, a 40-section long note) | Pass | Model + hosted |
| 25 out-of-subset samples refused "not editable" with a reason, opened read-only, bytes unchanged (task list, code, inline code, link, highlight, underline, strike, blockquote, rule, h4, alignment, nested list, two-paragraph item, `<ol start>`, unknown tag or attribute, `<br />`, `&quot;`, wrong mark order, split marks, text outside a block, raw newline, ending in an empty heading or item) | Pass | Model + hosted |
| No-ops do not mark the note changed: focus, caret moves, select all, scroll, resign and refocus, type-then-delete | Pass | Hosted + keyboard |
| Return at the end of an item adds an item; inside an item splits it | Pass | Hosted + keyboard |
| Return on an empty item leaves the list | Pass | Hosted + keyboard |
| Backspace at an item start lifts it; at the document start lifts the first item; at a paragraph after a list joins it into the last item | Pass | Hosted + keyboard |
| Tab does nothing; Shift-Tab lifts the item | Pass | Hosted (key command) |
| Ordered renumbering on add, delete and lift, read from drawn markers | Pass | Hosted |
| Return at the end of a heading starts a paragraph | Pass | Hosted |
| Toolbar: paragraph to list and back; bold and italic on a selection and from a caret | Pass | Hosted |
| Hard break in an item: stays one item, caret moves to the new line at the item's text x | Pass | Hosted + keyboard |
| Caret steps through a loaded hard break | Pass | Hosted |
| Selection across a list boundary; replacing it keeps the first paragraph's block | Pass | Hosted |
| Undo after list operations restores text and structure, also mixed with typing, Shift-Tab and bold | Pass | Hosted |
| Unicode: composed and decomposed é keep their bytes; the decomposed é and 👍🏽 delete whole; one caret step over 👍🏽 is 4 UTF-16 units | Pass | Hosted + keyboard |
| Right-to-left item: caret rects run right to left | Pass (OBSERVED) | Hosted |
| Caret visible at the end and middle of a long note, and while typing there | Pass with workaround 1 | Hosted |
| `scrollRangeToVisible` to the end of a long note | **Fail**: caret off screen | Hosted (OBSERVED) |
| Smart quotes, dashes, insert/delete: all `.default` on the text view | Recorded | Hosted (OBSERVED) |
| Smart punctuation while typing | **Not observable**: simulator typing applied no substitution with defaults on or off | Keyboard (OBSERVED) |
| Autocapitalisation in a new item | Not observable in the simulator | Keyboard |
| Light and dark rendering, markers drawn | Pass | Screenshots |

## Failures and findings

1. **`scrollRangeToVisible` stops short on a long note. TextKit 2 behaviour.**
   Smallest reproduction: load `Samples.long` (7,492 UTF-16 units) in a 500 pt tall view,
   put the caret at the end, call `scrollRangeToVisible`. The caret stays off screen.
   `contentSize.height` is a 7,229 pt estimate while real layout is about 8,849 pt, and
   UIKit will not scroll past `contentSize`. Laying out only up to the caret, or
   enumerating fragments with `.ensuresLayout`, left the caret y estimated; it moved
   about 800 pt on the next run loop. Workaround that passes:
   `ensureLayout(for: documentRange)` (about 5–6 ms for this note), then compute the
   caret rect and call `setContentOffset` directly. Caret-only layout passed in some runs
   and failed in others, so it is not relied on.
2. **A caret the code sets can land inside a grapheme. UIKit behaviour.** With
   `selectedRange` at 9 in `café cafe\u{301}` (between `e` and its combining accent),
   typing `!` gives `cafe!\u{301}`. The editor must snap any caret it sets (restore,
   search hit, deep link) to a grapheme boundary.
3. **`insertText` and `deleteBackward` from code skip `shouldChangeTextIn`. UIKit
   behaviour, found by the spike.** Early tests that called them directly saw raw tabs
   and no list logic. Only the keyboard path calls the delegate. List editing therefore
   lives in the delegate, and any toolbar or programmatic edit must go through the
   editor's own methods.
4. **An empty last list item has no terminator. Spike's model, handled.** The block
   attribute sits on the `\n`, so a final empty item would have nowhere to keep it. The
   editor adds a trailing paragraph after edits (as Tiptap's TrailingNode does), never on
   load, so stored bytes are untouched.
5. **Smart punctuation is untested.** `typeText` in the simulator bypasses the
   substitutions, so the result says nothing about a device.

## Workarounds the editor needs (iOS 27.2)

1. Scroll to the caret with full-document layout and `setContentOffset`.
2. List editing (Return, Backspace, Tab, Shift-Tab) in `shouldChangeTextIn`, and every
   programmatic edit through the editor, not `insertText`.
3. Snap carets the editor sets to grapheme boundaries.
4. A trailing paragraph after a final list or heading, on edit only.
5. Smart punctuation decided on a device. Likely: set iOS smart quotes and dashes to
   `.no` and apply the web's SmartTypography rules in the delegate, so both platforms
   write the same characters.

## Minimum iOS from documentation (not tested)

From the iOS 27.2 SDK headers:

- `NSTextLayoutManager` and `NSTextContentStorage`: iOS 15.
- `UITextView.textLayoutManager`, and TextKit 2 as the text view default: iOS 16.
- `NSTextList` and `NSParagraphStyle.textLists` in UIKit: iOS 7.
- Smart quotes, dashes, insert/delete traits: iOS 11.
- `@Observable` (used by the spike's host screen, and by the app): iOS 17.
- The spike builds with a deployment target of iOS 17.0 and no availability checks, so
  nothing it calls is marked newer than 17.0.

So the APIs allow 17.0. The headers do not say how they behave there. One header note
matters most: `NSTextList.includesTextListMarkers` and
`NSTextContentStorage.includesTextListMarkers` arrived in iOS 26, default `false`.
Whether the marker string is part of the content before iOS 26 is not documented, and
caret offsets, Backspace at an item start and the round trip all depend on it.

Before the minimum is fixed, these need a run on an iOS 17 runtime or device:

1. List markers drawn for `NSTextList` in a TextKit 2 `UITextView`, bullets and
   `{decimal}.`, and whether the marker string appears in the text content.
2. Renumbering redrawn after add, delete and lift.
3. Caret position and Backspace at an item start, with and without a marker string.
4. Caret after a trailing hard break (U+2028) in an item, and caret rects in RTL text.
   The plan notes known TextKit 2 caret bugs on 17 and 18.
5. `contentSize` estimation and the scroll workaround on a long note, and the cost of
   full-document layout.
6. No fallback to TextKit 1 during selection, editing, undo or spell check.
7. Selection handles across a list boundary.
8. Grapheme stepping and deletion for decomposed é and 👍🏽.
9. Undo grouping of typing with the editor's snapshot undo.

Running `xcodebuild test` from the README against an iOS 17.0 and a 17.4 simulator
covers 1–3, 5, 6, 8 and 9. Points 4 and 7 also need a look on a device.

## For 167-2 and 167-3 to 167-5

Keep:

- Semantic attributes for block and marks, with visual attributes derived in
  `willProcessEditing`. The text view never becomes the source of truth for structure.
- `\n` as paragraph separator and U+2028 as hard break; a paragraph's block read from
  its terminator.
- The strict parser rule: anything outside the subset is "not editable", never rewritten.
- The byte-compare round trip as the no-op check, and `isChanged` as a byte compare.
- Workarounds 1–4 above, and the harness approach: drive a real focused text view
  through the delegate path, read markers from layout fragments.
- The sample set and the not-editable list as the start of the editor's test corpus.

Throw away:

- `SpikeModel`'s model and parser as code. 167-2 owns the real schema and parser in
  `YidhanCore`; the spike's are a minimal stand-in.
- `SpikeApp.swift`, the toolbar, the sample menu and the HTML readout.
- Fonts and sizes in `Styling.swift`; `DESIGN.md` owns those.
- The whole-list refresh flag: renumbering worked without it.
- The project generator approach (a hand-built `.xcodeproj` under `ios/Spikes/`).

## Owner device checklist (real iPhone, not done)

- [ ] Caret and selection handles in bullet and ordered items, and across a list boundary.
- [ ] Hard break in an item: caret on the new line, at the item's text.
- [ ] Software keyboard Return and Backspace in lists, including Return on an empty item.
- [ ] Hardware keyboard: Tab does nothing, Shift-Tab lifts, Shift-Return makes a hard break.
- [ ] Smart quotes and dashes: what iOS substitutes with the defaults.
- [ ] Autocorrect and autocapitalisation at the start of a new item.
- [ ] Scroll a long note with the keyboard up; the caret stays visible while typing.
- [ ] Dictation into a list item.
- [ ] Right-to-left text: caret and selection.
- [ ] Emoji with a skin-tone modifier: one Backspace deletes it whole.
- [ ] If a device on iOS 17 is available, run the list under "Minimum iOS".

## Screenshots

iOS 27.2, light and dark: `screenshots/ios27.2-demo-light.png`,
`ios27.2-demo-dark.png`, `ios27.2-edit-light.png`, `ios27.2-edit-dark.png`.

## Outside this folder

Nothing changed. Theme colours come from `ios/Yidhan/Theme/` by file reference.
