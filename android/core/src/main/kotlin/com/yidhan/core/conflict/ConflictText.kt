package com.yidhan.core.conflict

import org.jsoup.Jsoup

/** What differs between two versions, for the conflict screen (`src/utils/conflictPreview.ts`). */
object ConflictText {
    private const val BLOCKS = "p,h1,h2,h3,h4,h5,h6,li,pre,blockquote"
    private const val NESTED = "p,li,pre,blockquote"
    private val spaces = Regex("[\\s\\p{Z}]+")

    /** The text of each innermost block, without the empty ones. */
    fun paragraphs(html: String): List<String> {
        val body = Jsoup.parseBodyFragment(html).body()
        // `select` finds the element itself too.
        val blocks = body.select(BLOCKS).filter { block -> block.select(NESTED).none { it !== block } }
        return blocks.ifEmpty { listOf(body) }.map { it.wholeText().trim() }.filter(String::isNotEmpty)
    }

    /** The paragraphs only one version has. One that is there twice counts twice. */
    class Changes(val onlyServer: List<String>, val onlyLocal: List<String>)

    fun changes(local: String, server: String): Changes {
        fun List<String>.without(other: List<String>): List<String> {
            val left = other.groupingBy { it }.eachCount().toMutableMap()
            return filter { line ->
                val count = left[line] ?: 0
                if (count > 0) left[line] = count - 1
                count == 0
            }
        }
        val (here, there) = paragraphs(local) to paragraphs(server)
        return Changes(there.without(here), here.without(there))
    }

    fun wordCount(html: String): Int = paragraphs(html).joinToString(" ").split(spaces).count(String::isNotEmpty)
}
