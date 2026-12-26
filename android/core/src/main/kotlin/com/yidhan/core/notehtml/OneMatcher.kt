package com.yidhan.core.notehtml

import java.util.regex.Matcher

// One matcher for the whole text. Kotlin's own `replace` and `findAll` make one for each match,
// and on Android each copies the text: a list of 20,000 items took gigabytes of copying.

/** Every match of [pattern], in order. Read the matcher inside [body] only: it moves on. */
internal inline fun String.forEachMatch(pattern: Regex, body: (Matcher) -> Unit) {
    val matcher = pattern.toPattern().matcher(this)
    while (matcher.find()) body(matcher)
}

/** Each match of [pattern] replaced by what [with] gives for it. */
internal inline fun String.replacingEach(pattern: Regex, with: (Matcher) -> String): String {
    val text = this
    var done = 0
    return buildString(length) {
        text.forEachMatch(pattern) {
            append(text, done, it.start()).append(with(it))
            done = it.end()
        }
        append(text, done, text.length)
    }
}

/** A group's text, or nothing when it took no part in the match. */
internal operator fun Matcher.get(group: Int): String = group(group).orEmpty()
