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
            val single = blocks.singleOrNull()
            // Words from inside one item or quote are no list or quote to another app. An editor reads those from the context.
            val body = if (single is Item) listOf(EditorBlock.Paragraph()) else if (single != null) listOf(single.inQuotes(emptyList())) else blocks
            val html = NoteHtmlSerializer.serialize(EditorText(content.text, content.marks, body, content.links).document())
            return CopiedText(content.text, EditorHtml.withContext(html, depth(body.first()), depth(body.last()), single))
        }

        /** How many nodes ProseMirror opens to reach the text: the paragraph, each quote, and a list and an item for each level. */
        private fun depth(block: EditorBlock) = 1 + block.quotes.size + 2 * ((block as? Item)?.path?.size ?: 0)

        /**
         * The blocks without the lists around the first item, which nothing in the selection shows.
         * Later items of those lists go on in the first item's own list when it is of their kind.
         */
        private fun rooted(blocks: List<EditorBlock>): List<EditorBlock> {
            var lists = blocks.maxOf(EditorBlock::highestNumber)
            val tree = ListTree(blocks) { ++lists }
            val first = tree.path(0).orEmpty()
            val new = mutableMapOf<List<ListLevel>, List<ListLevel>>()
            for (i in blocks.indices) {
                val path = tree.path(i) ?: continue
                val goesOn = first.size > path.size && first.isIn(path) && path.last().kind == first.last().kind
                new[path] = if (goesOn) listOf(first.last()) else new[path.dropLast(1)].orEmpty() + path.last()
                tree.blocks[i] = (tree.blocks[i] as Item).movedTo(new.getValue(path))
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
    /** [list] is the kind of the list the text comes from an item of, when the HTML does not say so, and [checked] the item's tick. [quotes] is how many quotes that is in. */
    class Context(val list: ListKind?, val checked: Boolean = false, val quotes: Int = 0)

    private const val QUOTE = "\"blockquote\""
    private const val ATTRIBUTE = "data-pm-slice"
    private val VALUE = Regex("$ATTRIBUTE\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')")

    private val TICK = Regex("(?:\"|&quot;)checked(?:\"|&quot;):true")

    /** [single] is the only paragraph the HTML holds, whose lists and quotes it leaves out. */
    fun withContext(html: String, start: Int, end: Int, single: EditorBlock?): String {
        val item = single as? Item
        val list = when (item?.kind) {
            null -> null
            ListKind.BULLET -> "\"bulletList\",null,\"listItem\",null"
            ListKind.ORDERED -> "\"orderedList\",null,\"listItem\",null"
            ListKind.TASK -> "\"taskList\",null,\"taskItem\",{\"checked\":${item.checked}}"
        }
        val around = (List(single?.quotes?.size ?: 0) { "$QUOTE,null" } + listOfNotNull(list)).joinToString(",")
        return html.replaceFirst(">", " $ATTRIBUTE=\"$start $end [${around.replace("\"", "&quot;")}]\">")
    }

    /** Null for HTML no such editor copied. */
    fun contextOf(html: String): Context? {
        val match = VALUE.find(html) ?: return null
        val around = match.groupValues[1] + match.groupValues[2]
        val quotes = around.replace("&quot;", "\"").split(QUOTE).size - 1
        val kinds = mapOf("bulletList" to ListKind.BULLET, "taskList" to ListKind.TASK, "orderedList" to ListKind.ORDERED)
        val (name, list) = kinds.maxBy { around.lastIndexOf(it.key) }.takeIf { it.key in around } ?: return Context(null, quotes = quotes)
        return Context(list, list == ListKind.TASK && TICK.containsMatchIn(around.substringAfterLast(name)), quotes)
    }
}
