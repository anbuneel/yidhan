# iOS 17.5 simulator run

The app's minimum is iOS 17.0. Until 2026-12-14 nothing had run on iOS 17. This page
records the first run, on the iOS 17.5 simulator, beside the same run on iOS 27.2.

Two limits. 17.5 is not 17.0: iOS 17.0 to 17.4 are still unverified. A simulator is not
a device: touch, selection handles and Face ID did not run.

## What ran

Xcode 27.2, the iOS 17.5 runtime (21F79) and iOS 27.2, an iPhone 15 simulator on each.
`main` at `eaebb00`. No server and no account: the self-checks use the in-memory server.

| Check | iOS 27.2 | iOS 17.5 |
|---|---|---|
| TextKit 2 spike tests (draft PR #332), 48 tests | all pass | 46 pass, 2 fail |
| `YidhanCore-Package` tests on the simulator, 1,633 tests | 1 fail | the same 1 fail |
| The 9 editor suites in those tests | pass | pass |
| App build, the CI command | succeeds | succeeds (one build, minimum 17.0) |
| `-EditorSelfCheck` | 39 pass, 0 fail | 39 pass, 0 fail |
| `-SyncSelfCheck` | 21 pass, 0 fail | 21 pass, 0 fail |
| `-SetupSelfCheck` | 8 pass, 0 fail | 8 pass, 0 fail |
| Launch with no `Local.xcconfig` | — | "Not configured", no crash |
| Screens by eye: editor lists, task lists, headings, library, privacy cover, light and dark | baseline | same; only system chrome differs |

Five select-all checks were added to `-EditorSelfCheck` on 2026-12-14 (PR 366).

No "Symbol not found", availability error or crash on launch on 17.5.

## Failures

**Spike, two tests, 17.5 only:** `testSelectAllAndTypeReplacesEverything` and
`testOrderedListRenumbersWhenAnItemIsDeleted`. Both throw `NSRangeException` inside
UIKit's keyboard tokenizer. In an app that is a crash. The spike sets the text view's
selection inside `beginEditing()`/`endEditing()` on the text storage
(`SpikeEditor.swift`, `replaceAcrossParagraphs`). On 17.5 the keyboard then reads the
document while the storage still holds unprocessed edits. 27.2 tolerates this.

The shipped editor sets its selection outside any editing session
(`NoteEditorController.setSelection`). Its self-check "selection across items deleted",
the same edit as the second spike test, passes on 17.5. The shipped editor also passes
select all then type, delete and paste, a selection across numbered items typed over,
and select all in an empty note, each with undo, on the 17.5 and 27.2 simulators. Wrapping
the editor's `perform` in an editing session on purpose brings the spike's crash back on
17.5 only. That is why the selection must stay outside an editing session.

**Package, one test, both runtimes:**
`KeptDraftShouldNotFireTests.aSlotThatIsMalformedOrLeavesTheFolderIsRefusedAndSkipped`.
The test writes a file whose name differs from an existing one only in case. The
simulator's disk is case-insensitive and iOS refuses the write ("file exists"). It passes
under `swift test` on macOS. Not an iOS 17 issue. The test was fixed in PR 366, and the
package tests now pass on both simulators.

## The spike's nine behaviours on 17.5

From `ios/Spikes/TextKit2Spike/RESULTS.md` on the spike branch.

1. List markers drawn, marker not in the text: pass.
2. Renumbering after add, delete, lift: pass in the shipped editor; the spike's delete
   test crashed (above).
3. Caret and Backspace at an item start: pass.
4. Caret after a trailing hard break: same as 27.2. RTL caret rects run right to left,
   but a Hebrew list item sits at the left edge on 17.5 and at the right edge on 27.2.
   Needs a look on a device.
5. Long note: the scroll workaround keeps the caret visible; the cheaper caret-only
   layout does not on 17.5. The shipped 5,000-paragraph check passes.
6. No fallback to TextKit 1: pass.
7. Selection handles across a list boundary: not verified (needs touch on a device).
8. Grapheme stepping and deletion for é and 👍🏽: pass.
9. Undo grouping: pass.

## Still unverified

- iOS 17.0 to 17.4.
- Any device. Behaviours 4 (RTL item placement, caret after a hard break by eye) and 7.
- The iOS 17 branch of `SystemBiometricKeychain.biometricState()` (Face ID did not run).
- Anything that needs touch: typing on screen, menus, swipes, sheets.
- The on-screen keyboard's own select-all, and touch selection handles.
- Paste from another app.

Whether the minimum stays at 17.0 is the owner's decision.
