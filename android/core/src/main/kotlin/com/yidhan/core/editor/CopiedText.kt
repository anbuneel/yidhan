package com.yidhan.core.editor

import com.yidhan.core.editor.EditorBlock.Item
import com.yidhan.core.editor.EditorBlock.Paragraph
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.notehtml.NoteHtmlSerializer

/**
 * A selection on its way out, to this editor or to another app: the words alone, and the same words
 * as HTML with their marks, headings and lists. Neither holds anything outside the selection.
 */
class CopiedText private constructor(val text: String, val html: String) {
    internal companion object {
        /** [checked] is the tick of the checklist item the first paragraph is in. That item can start before the selection. */
        fun of(content: EditorText, checked: Boolean): CopiedText {
            val blocks = rooted(content.blocks, checked)
            val single = blocks.singleOrNull()
            // Words from inside one item or quote are no list or quote to another app. An editor reads those from the context.
            val body = if (single != null) listOf(single.at(emptyList())) else blocks
            val html = NoteHtmlSerializer.serialize(EditorText(content.text, content.marks, body, content.links).document())
            return CopiedText(content.text, EditorHtml.withContext(html, depth(blocks.first(), single), depth(blocks.last(), single), single))
        }

        /** How many nodes ProseMirror opens to reach the text: the paragraph, each quote, and a list and an item for each level. */
        private fun depth(block: EditorBlock, single: EditorBlock?) = 1 + if (single != null) 0 else block.places.size + block.places.count { it is ListLevel }

        /**
         * The blocks without the lists around the first one, which nothing in the selection shows, but for the
         * one it is an item of. Later blocks of those lists go on in that one when it is of their kind.
         */
        private fun rooted(blocks: List<EditorBlock>, checked: Boolean): List<EditorBlock> {
            val head = blocks[0]
            // A paragraph from further down in an item starts the item now.
            val list = (head.places.lastOrNull() as? ListLevel)?.takeIf { head is Item || head is Paragraph }
            val gone = head.places.filterTo(mutableSetOf()) { it is ListLevel && it != list }
            val first = head.places - gone
            val joined = mutableSetOf<Place>()
            return blocks.mapIndexed { i, block ->
                if (i == 0) return@mapIndexed if (list != null) Item(first, checked && list.isTask, head.align) else block.at(first)
                val own = (block as? Item)?.list
                if (own != null && gone.remove(own) && own.kind == list?.kind) joined += own
                val at = block.places.indexOfLast { it in joined }
                block.at(if (at >= 0) first + block.places.drop(at + 1) else block.places - gone)
            }
        }

        /** The same block in these places. An item that is in no list now is a paragraph. */
        private fun EditorBlock.at(places: List<Place>): EditorBlock = when (this) {
            is Paragraph -> copy(places = places)
            is EditorBlock.Heading -> copy(places = places)
            is EditorBlock.Code -> copy(places = places)
            is EditorBlock.Rule -> copy(places = places)
            is Item -> if (places.lastOrNull() is ListLevel) copy(places = places) else Paragraph(places, align)
        }
    }
}

/**
 * ProseMirror's mark on HTML it copied, `data-pm-slice`: how deep the first and the last text are,
 * and the nodes around it that the HTML leaves out. The web's editor writes and reads it, so a copy
 * keeps its lists and its spaces between the two.
 */
internal object EditorHtml {
    /** What the HTML leaves out of the text's surroundings, outermost first: null for a quote, or a list's kind. [checked] is the tick of the item it is in. */
    class Context(val around: List<ListKind?>, val checked: Boolean = false)

    private const val ATTRIBUTE = "data-pm-slice"
    private val VALUE = Regex("$ATTRIBUTE\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')")
    private val AROUND = Regex("\"(blockquote|bulletList|orderedList|taskList)\"")
    private val TICK = Regex("\"checked\":true")

    /** [single] is the only paragraph the HTML holds, whose lists and quotes it leaves out. */
    fun withContext(html: String, start: Int, end: Int, single: EditorBlock?): String {
        val around = single?.places.orEmpty().joinToString(",") {
            when ((it as? ListLevel)?.kind) {
                null -> "\"blockquote\",null"
                ListKind.BULLET -> "\"bulletList\",null,\"listItem\",null"
                ListKind.ORDERED -> "\"orderedList\",null,\"listItem\",null"
                ListKind.TASK -> "\"taskList\",null,\"taskItem\",{\"checked\":${(single as? Item)?.checked == true}}"
            }
        }
        return html.replaceFirst(">", " $ATTRIBUTE=\"$start $end [${around.replace("\"", "&quot;")}]\">")
    }

    /** Null for HTML no such editor copied. */
    fun contextOf(html: String): Context? {
        val match = VALUE.find(html) ?: return null
        val value = (match.groupValues[1] + match.groupValues[2]).replace("&quot;", "\"")
        val names = AROUND.findAll(value).toList()
        val around = names.map {
            when (it.groupValues[1]) {
                "bulletList" -> ListKind.BULLET
                "orderedList" -> ListKind.ORDERED
                "taskList" -> ListKind.TASK
                else -> null
            }
        }
        // Only a list the text starts an item of can be told. Quotes stay.
        val kept = around.filterIndexed { i, list -> list == null || i == around.lastIndex }
        return Context(kept, around.lastOrNull() == ListKind.TASK && TICK.containsMatchIn(value.substring(names.last().range.first)))
    }
}
