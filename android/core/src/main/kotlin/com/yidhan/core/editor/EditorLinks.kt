package com.yidhan.core.editor

import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.LinkHref

/**
 * What the Link dialog works on: the selection, widened to the whole link it starts in, and that
 * link's address, or null where there is none yet. The web's popover does the same.
 */
data class EditorLinkTarget(val selection: TextSelection, val href: String?)

/**
 * The web's rules for links (Tiptap's Link extension, `EditorLinks.swift`). A link goes on for text
 * typed at its end, but not for a space there, a new paragraph or a hard break. The last word before
 * a space or a line end becomes a link by itself when linkify reads it as an address.
 *
 * Nothing here makes a link the fidelity gate would refuse ([LinkHref]). The note could then never be
 * opened for editing again.
 */
internal class EditorLinks(private val buffer: EditorBuffer) {
    private val code = MarkBits.of(EditableMark.CODE)

    /** The whole link on the character after [at], or else on the one before it, and its address. */
    fun around(at: Int): EditorLinkTarget? {
        val first = buffer.paragraphStart(at)
        val marks = buffer.marks(first, buffer.contentEnd(at))
        val seed = listOf(at - first, at - first - 1).firstOrNull { marks.getOrElse(it) { 0 } and MarkBits.LINK != 0 } ?: return null
        val link = marks[seed] and MarkBits.LINK
        var from = seed
        var to = seed + 1
        while (from > 0 && marks[from - 1] and MarkBits.LINK == link) from--
        while (to < marks.size && marks[to] and MarkBits.LINK == link) to++
        return EditorLinkTarget(TextSelection(first + from, first + to), buffer.links.href(link))
    }

    /** The address of the first link in [range], when all its text is in a link or is code, which holds none (`isMarkActive`). */
    fun activeIn(range: TextSelection): String? {
        val marks = buffer.marks(range.start, range.end)
        val counted = marks.indices.filter { buffer.text[range.start + it] != '\n' || marks[it] and MarkBits.BREAK.inv() != 0 }
        if (counted.any { marks[it] and (MarkBits.LINK or code) == 0 }) return null
        return counted.firstOrNull { marks[it] and MarkBits.LINK != 0 }?.let { buffer.links.href(marks[it]) }
    }

    /** What Tiptap's two plugins do after an edit put the text from [from] until [to] there. It changes marks only, and none in a code block. */
    fun afterInsert(from: Int, to: Int) {
        if (!buffer.block(buffer.paragraphStart(from)).holdsMarks) return
        endBeforeSpace(from, to)
        linkLastWord(from, to)
    }

    /** `unlinkTrailingWhitespace`: a space that came at the end of a link is not in it, unless the link goes on after it. */
    private fun endBeforeSpace(from: Int, to: Int) {
        var start = to
        while (start > from && buffer.text[start - 1] != '\n' && LinkHref.isLinkWhitespace(buffer.text[start - 1])) start--
        if (start == to) return
        val marks = buffer.marks(start, to)
        val links = marks.map { it and MarkBits.LINK }.filter { it != 0 }
        if (links.isEmpty()) return
        if (to < buffer.text.length && buffer.marks(to, to + 1)[0] and MarkBits.LINK in links) return
        buffer.setMarks(start, IntArray(marks.size) { marks[it] and MarkBits.LINK.inv() })
    }

    /** `autolink`: runs when the edit ends in a space, or touched more than one paragraph. Then it is the first one's last word. */
    private fun linkLastWord(from: Int, to: Int) {
        fun isSpace(i: Int) = buffer.text[i] == '\n' || LinkHref.isLinkWhitespace(buffer.text[i])
        val first = buffer.paragraphStart(from)
        val isSplit = buffer.paragraphStart(to) != first
        if (!isSplit && (from == to || !isSpace(to - 1))) return
        var end = if (isSplit) buffer.contentEnd(from) else to
        while (end > first && isSpace(end - 1)) end--
        var start = end
        while (start > first && !isSpace(start - 1)) start--
        val word = buffer.text.substring(start, end)
        if (!Linkify.canHoldLink(word)) return
        val found = Linkify.tokenize(word)
        if (!isLinkAlone(found)) return
        for (link in found) {
            val href = addressOf(link) ?: continue
            val marks = buffer.marks(start + link.start, start + link.end)
            if (marks.any { it and (MarkBits.LINK or code) != 0 }) continue
            val bits = buffer.links.bits(href)
            buffer.setMarks(start + link.start, IntArray(marks.size) { MarkBits.add(marks[it], bits) })
        }
    }

    /** `isValidLinkStructure`: one link, or one in `()` or `[]`. */
    private fun isLinkAlone(found: List<Linkify.Match>) = when (found.size) {
        1 -> found[0].isLink
        3 -> found[1].isLink && found[0].value + found[2].value in setOf("()", "[]")
        else -> false
    }

    companion object {
        private val SCHEME = Regex("[A-Za-z][A-Za-z0-9+.\\-]*:")
        private val IPV4 = Regex("[0-9]{1,3}(?:\\.[0-9]{1,3}){3}")

        /** The address [link] may be stored with, or null when it stays plain text. */
        fun addressOf(link: Linkify.Match): String? =
            link.href.takeIf { link.isLink && LinkHref.tiptapAllows(link.value) && shouldLink(link.value) && LinkHref.isKeptByWeb(it) }

        /** Tiptap's `shouldAutoLink`: with no scheme, only a host with a dot that is no IPv4 address. */
        private fun shouldLink(url: String): Boolean {
            val scheme = SCHEME.matchAt(url, 0)
            if (scheme != null && ('@' !in url || url.startsWith("//", scheme.range.last + 1))) return true
            val host = url.substringAfterLast('@').takeWhile { it !in "/?#:" }
            return '.' in host && !IPV4.matches(host)
        }
    }
}
