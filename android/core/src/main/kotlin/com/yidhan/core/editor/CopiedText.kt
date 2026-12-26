package com.yidhan.core.editor

import com.yidhan.core.editor.EditorBlock.Item
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.notehtml.NoteHtmlSerializer

/**
 * A selection on its way out, to this editor or to another app: the words alone, and the same words
 * as HTML with their marks, headings and lists. Neither holds anything outside the selection.
 */
class CopiedText private constructor(val text: String, val html: String) {
    internal companion object {
        fun of(content: EditorText): CopiedText {
            val blocks = rooted(content.blocks)
            val item = blocks.singleOrNull() as? Item
            // Words from inside one item are no list to another app. An editor reads the item from the context.
            val body = if (item == null) blocks else listOf(EditorBlock.Paragraph)
            val html = NoteHtmlSerializer.serialize(EditorText(content.text, content.marks, body).document())
            return CopiedText(content.text, EditorHtml.withContext(html, depth(body.first()), depth(body.last()), item?.kind))
        }

        /** How many nodes ProseMirror opens to reach the text: the paragraph, and a list and an item for each level. */
        private fun depth(block: EditorBlock) = 1 + 2 * ((block as? Item)?.path?.size ?: 0)

        /**
         * The blocks without the lists around the first item, which nothing in the selection shows.
         * Later items of those lists go on in the first item's own list when it is of their kind.
         */
        private fun rooted(blocks: List<EditorBlock>): List<EditorBlock> {
            var lists = blocks.maxOf { (it as? Item)?.path?.maxOf(ListLevel::list) ?: 0 }
            val tree = ListTree(blocks) { ++lists }
            val first = tree.path(0).orEmpty()
            val new = mutableMapOf<List<ListLevel>, List<ListLevel>>()
            for (i in blocks.indices) {
                val path = tree.path(i) ?: continue
                val goesOn = first.size > path.size && first.isIn(path) && path.last().kind == first.last().kind
                new[path] = if (goesOn) listOf(first.last()) else new[path.dropLast(1)].orEmpty() + path.last()
                tree.blocks[i] = Item(new.getValue(path))
            }
            tree.repair()
            return tree.blocks
        }
    }
}

/**
 * ProseMirror's mark on HTML it copied, `data-pm-slice`: how deep the first and the last text are,
 * and the nodes around it that the HTML leaves out. The web's editor writes and reads it, so a copy
 * keeps its lists and its spaces between the two.
 */
internal object EditorHtml {
    /** [list] is the kind of the list the text comes from an item of, when the HTML does not say so. */
    class Context(val list: ListKind?)

    private const val ATTRIBUTE = "data-pm-slice"
    private val VALUE = Regex("$ATTRIBUTE\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')")

    fun withContext(html: String, start: Int, end: Int, list: ListKind?): String {
        val around = when (list) {
            null -> ""
            ListKind.BULLET -> "\"bulletList\",null,\"listItem\",null"
            ListKind.ORDERED -> "\"orderedList\",null,\"listItem\",null"
        }
        return html.replaceFirst(">", " $ATTRIBUTE=\"$start $end [${around.replace("\"", "&quot;")}]\">")
    }

    /** Null for HTML no such editor copied. */
    fun contextOf(html: String): Context? {
        val match = VALUE.find(html) ?: return null
        val around = match.groupValues[1] + match.groupValues[2]
        val kinds = mapOf("bulletList" to ListKind.BULLET, "taskList" to ListKind.BULLET, "orderedList" to ListKind.ORDERED)
        return Context(kinds.maxByOrNull { around.lastIndexOf(it.key) }?.takeIf { it.key in around }?.value)
    }
}
