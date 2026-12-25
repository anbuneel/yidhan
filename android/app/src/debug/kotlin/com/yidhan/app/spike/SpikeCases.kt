package com.yidhan.app.spike

/** One thing for the owner to do on a phone. [start] uses SpikeDocument.of's line format. */
internal class SpikeCase(val name: String, val steps: String, val expect: String, vararg val start: String)

private val long = Array(400) { i ->
    if (i % 5 == 0) "- item *$i*" else "Line $i of a long note, with enough words in it to wrap on a phone."
}

/** The K4 cases, in the plan's order. RESULTS.md has the same numbers. */
internal val spikeCases = listOf(
    SpikeCase(
        "1a Composing across a boundary",
        "Tap at the end of \"hello\", so the keyboard underlines it. Type s, then Space.",
        "Reads \"hellos world\". \"he\" is plain and \"llos\" is bold.",
        "he*llo* world",
    ),
    SpikeCase(
        "1b Backspace across a boundary",
        "Tap at the end of \"hello\". Press Backspace 4 times, slowly. Type ey, then Space.",
        "Reads \"hey world\". No letter is doubled or lost.",
        "he*llo* world",
    ),
    SpikeCase(
        "1c Bold in the middle of a word",
        "Tap in the empty note. Type he, press B, type llo, press B, type s, then Space.",
        "Reads \"hellos\", with \"llo\" bold.",
        "",
    ),
    SpikeCase(
        "2a Autocorrect in bold",
        "Tap at the end of \"see\". Type a space, press B, type teh, then Space.",
        "If the keyboard corrects it, \"the\" is bold. \"see\" and \"now\" stay plain.",
        "see now",
    ),
    SpikeCase(
        "2b Suggestion over a bold word",
        "Tap inside \"recieve\". Pick \"receive\" from the suggestions above the keyboard.",
        "\"receive\" is bold, its neighbours are plain, and it is there once.",
        "please *recieve* this",
    ),
    SpikeCase(
        "2c Glide typing",
        "Tap at the end. Press B, then glide a word. Glide a second word.",
        "Both words are bold, with one space between them.",
        "one ",
    ),
    SpikeCase(
        "3 Select all, then type",
        "Long-press a word, Select all, then type hello and Space.",
        "One heading reading \"hello\", with an empty line after it. No marker is left behind.",
        "# Title", "one *two* three", "- a", "- b", "",
    ),
    SpikeCase(
        "4a Hard break in an item",
        "Tap at the end of \"one\". Press Break, then type more.",
        "\"more\" is under \"one\", at the same indent, with no bullet of its own.",
        "- one", "- two", "",
    ),
    SpikeCase(
        "4b Return in a list",
        "Tap at the end of \"one\". Press Return, type new, press Return twice, type out.",
        "\"new\" is item 2. \"out\" is a plain line. \"two\" starts again at 1.",
        "1. one", "1. two", "",
    ),
    SpikeCase(
        "4c Backspace at an item start",
        "Tap just before \"two\". Press Backspace once, then once more.",
        "First press: \"two\" is a plain line. Second press: it joins \"one\".",
        "- one", "- two", "",
    ),
    SpikeCase(
        "4d Backspace at the very start",
        "Tap just before \"one\". Press Backspace once.",
        "\"one\" becomes a plain line. (Some keyboards send nothing here.)",
        "- one", "",
    ),
    SpikeCase(
        "5a Undo",
        "Tap at the end. Press B, type three words, then press Undo until nothing changes. Press Redo to the end.",
        "Words go one at a time and come back bold. \"two\" stays bold throughout.",
        "one *two* ",
    ),
    SpikeCase(
        "5b Undo while composing, then type",
        "Tap at the end. Type hel (no Space), press Undo, then type x and Space.",
        "Reads \"one x\". \"hel\" does not come back.",
        "one ",
    ),
    SpikeCase(
        "5c The keyboard's own undo",
        "Select \"two\" and delete it. Use the keyboard's undo button, if it has one.",
        "\"two\" comes back bold.",
        "one *two* three",
    ),
    SpikeCase(
        "6a A long note with the keyboard open",
        "Fling to the end, tap the last line, type a few lines. Then the same in the middle.",
        "The caret stays above the keyboard, the page does not jump, and letters keep up.",
        *long,
    ),
    SpikeCase(
        "6b Closing and opening the keyboard",
        "Tap in the middle. Close the keyboard, open it again, turn the phone, turn it back.",
        "The caret is on screen each time the keyboard opens.",
        *long,
    ),
    SpikeCase(
        "7 Voice typing",
        "Tap at the end. Dictate a short sentence.",
        "The sentence is there once. \"two\" stays bold.",
        "one *two* ",
    ),
    SpikeCase(
        "8 Paste bold text",
        "Copy bold text from a web page. Tap at the end and paste it.",
        "The words arrive, plain.",
        "one ",
    ),
)
