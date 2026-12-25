# K4-1 editor spike: results

`EditText` with spans, for the Android editor. Throwaway code, debug builds only. Date: 2026-12-25.

## Verdict

**Go on `EditText`, with the seven workarounds below. The go is provisional until the
owner has run the checklist on a phone.** Every K4 case passes when the calls Android
documents for keyboards are sent to the real `EditText`. No real keyboard has typed into
it yet, so nothing here shows what Gboard or Samsung Keyboard actually send.

**The phone run is deferred** (2026-12-25): the owner has no Android phone. It moves to
before the public release, and K4-2 goes ahead on this provisional go. The checklist below
is unchanged, so it can be run then. Until it is, no keyboard result here is final.

What would turn it into a no-go: a keyboard that loses or doubles letters in cases 1, 2 or
5 because the editor changed spans or text while a word was composing.

## How it was checked

- **Tests:** Robolectric runs Android's own `EditText`, `SpannableStringBuilder`, input
  connection and text layout on the JVM, for Android 9 (API 28, our minimum) and 15 (API
  35). Keys and composing text go through the editor's real `InputConnection`.
- **Not covered by the tests:** any real keyboard, the timing of its calls, touch, selection
  handles, a phone's speed, and Samsung's changes to Android's text code. The tests also run
  the draw frames themselves, because Robolectric does not draw on its own.
- `PlatformBaselineTest` records what a plain `EditText` does. Each of its tests is the
  reason for a workaround. If one fails on a newer Android, that workaround may go.

Run them: `./gradlew :app:testDebugUnitTest --tests '*spike*'`

## The cases

"Proven" means proven by a test on both Android versions unless a version is named.

| K4 case | Proven by tests | Still needs the owner's hands |
|---|---|---|
| **Composing text across a span boundary** | Each letter keeps its own mark, bold to plain and plain to bold. Switching bold on mid-word works. A word taken over and left alone changes nothing. A composing word is never handed to a save | 1a, 1b, 1c: what each keyboard sends, and that no letter is lost or doubled |
| **Autocorrect replacing a styled word** | The word keeps its bold and its neighbours stay plain: by `commitCorrection` and `commitText`, with the space in the same call, with a longer or shorter word, and by `replaceText` (Android 14 and later; tested on 15) | 2a, 2b, 2c: real corrections, the suggestion strip, glide typing |
| **Select all, then type** | One block is left, of the first block's kind, with no stray spans. Undo restores everything | 3: how the keyboard restarts after it |
| **Hard break in a list item** | One item, one marker, same indent, `<br>` in the HTML. Backspace joins the lines. Shift+Return does the same as the button | 4a: caret position and look |
| **Lists** (not a K4 case, but the editor needs them) | Return splits, renumbers, and leaves the list from an empty item. Backspace at an item start lifts it. Both by input connection and by key event | 4b, 4c, and 4d: whether a keyboard sends anything for Backspace at the very start of a note |
| **Undo** | One step per word; a correction is its own step; marks and blocks come back; redo returns them. The button, Ctrl+Z and the keyboard's undo command all reach it. Undo mid-word ends the composing word | 5a, 5b, 5c: 5b matters most, since the keyboard must drop the word it was composing |
| **Scrolling a long note with the keyboard open** | 400 paragraphs, 16,369 characters: the caret is on screen after the view shrinks, while typing and after Return, at the end and in the middle | 6a, 6b: flinging, speed, jumps, turning the phone |

One more test sends 60 random keyboard calls for each of 40 seeds. The text and caret match
a plain `EditText` after every call, every paragraph has exactly one block span, and undoing
everything returns the first document.

Dictation (7) and pasting bold text (8) are on the checklist too. Bold sent by a keyboard is
proven to be dropped; a paste from another app is not tested.

## What Android does, and the workaround for each

1. **A replace drops marks inside it.** Taking over the word "he**llo**" and typing one
   letter loses the bold. A mark that covers the whole word survives.
   *Workaround:* `EditRules`. Record marks before each change, compare the letters after it,
   and write the marks back. Letters that did not change keep theirs; new letters take the
   mark being typed into. It runs after every change, whoever made it.
2. **Keyboards add their own spans**, including an underline on the composing word.
   *Workaround:* own span classes (`MarkSpan`, `BlockSpan`). The serializer reads nothing
   else. This matters for K8, where underline becomes a real mark.
3. **Android's undo stores plain strings.** Bold does not come back.
   *Workaround:* our own undo history. It must also catch Ctrl+Z and
   `android.R.id.undo`, which keyboards and menus send, and call `restartInput` after.
4. **U+2028 does not break the line.** iOS uses it for a hard break; Android draws one line.
   *Workaround:* a hard break is `\n` with a break mark on it, and only an unmarked `\n`
   ends a paragraph. A marker is then drawn only on the line where the item starts.
5. **An empty last line gets no paragraph spans**, so an empty last item has no bullet or
   indent (`Layout.getParagraphSpans`).
   *Workaround:* add an empty paragraph after a final list or heading, on an edit and never
   on load. iOS and the web do the same.
6. **Every styled span after the caret slows each letter.** Android measures the paragraph
   of every such span again, twice, because its position moved. In the long note a letter
   cost 20 to 28 ms on this computer, against about 1 ms in a plain `EditText`.
   *Workaround:* `QuietEditable` hides pure moves from the layout, as AndroidX's EmojiCompat
   does. A letter now costs 3 to 5 ms. Tests check that the layout still equals a fresh one.
   It matches a private Android class by name; if that name changes, typing gets slow again
   but stays correct. A phone's speed is not measured.
7. **An `EditText` that scrolls itself has no fling.**
   *Workaround:* let it grow to its full height inside a `ScrollView`. Android then scrolls
   to the caret by itself, including when the keyboard opens. (No fling is from Android's
   documented behaviour, not from a test here.)

Backspace at an item start also needs catching in two places, `deleteSurroundingText` and
the Delete key, because keyboards use either.

## Rules for the save (K4-5)

- Never store while a word is composing: `htmlToSave()` returns null.
- Most keyboards keep the last word composing until a space. So leaving the note must end
  the composing word first (`settle()`), or that word is not saved.

## Known gaps in the spike

- A letter typed where it repeats its neighbour across a boundary ("l" before the bold in
  "hel**lo**") may take the neighbour's mark. The text is right either way.
- Two lists of the same kind side by side read as one list.
- Marks on a hard break are not written to the HTML.
- Undo copies the whole note at each change (about 0.8 ms of the 3 to 5 ms).
- There is no HTML parser, title field, or paste handling beyond dropping foreign styles.

## For K4-2 and K4-3

Keep: the idea of `EditRules`, `QuietEditable`, the own span classes, `\n` plus a break
mark, the undo hooks, the `ScrollView` host, and `Keyboard.kt` with both test files.

Throw away: `SpikeDocument` and its HTML (K4-2 owns the schema), the whole-note undo copies
(K4-3 should store the changed range), and the screen.

## The owner's run

Needs a phone. An emulator has Gboard on Google Play images, which is worth a first pass,
but it is not a substitute for a phone.

1. Install the debug build: `docs/setup/android-build.md`, "Run on a phone". Open the
   **Yidhan gallery** icon, then **Editor spike (K4-1)**.
2. In the keyboard's settings, turn on auto-correction, suggestions and glide typing.
3. Do the 18 cases in order. The screen shows the steps and what to expect. Press **Pass**
   or **Fail** right after each one. **Reset** starts a case again.
4. Press **Copy** and paste the report into the pull request. For a failed case it holds what the
   keyboard sent, which becomes a test. Type only the sample words: the report includes
   the text.
5. On a Samsung phone, do it once with Samsung Keyboard and once with Gboard (Settings >
   General management > Keyboard list and default).

| Case | Gboard | Samsung Keyboard |
|---|---|---|
| 1a Composing across a boundary | | |
| 1b Backspace across a boundary | | |
| 1c Bold in the middle of a word | | |
| 2a Autocorrect in bold | | |
| 2b Suggestion over a bold word | | |
| 2c Glide typing | | |
| 3 Select all, then type | | |
| 4a Hard break in an item | | |
| 4b Return in a list | | |
| 4c Backspace at an item start | | |
| 4d Backspace at the very start | | |
| 5a Undo | | |
| 5b Undo while composing, then type | | |
| 5c The keyboard's own undo | | |
| 6a A long note with the keyboard open | | |
| 6b Closing and opening the keyboard | | |
| 7 Voice typing | | |
| 8 Paste bold text | | |
