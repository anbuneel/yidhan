package com.yidhan.core.notehtml

/**
 * A stretch of a block's text as the reader sees it, with the marks around it.
 *
 * [runs] flattens a block's inline tree and applies the whitespace rules ProseMirror applies
 * when the web editor loads stored HTML, so a note reads the same on both: runs of ASCII
 * whitespace collapse to one space, and a space at the start of a block, after a hard break,
 * after another space, or at the end of the block is dropped. Non-breaking spaces are text
 * and stay. The model is not changed; this is display only.
 */
data class InlineRun(
    /** The text to show. A hard break is a run of its own whose text is "\n". */
    val text: String,
    /** The marks around this text, outermost first. */
    val marks: List<InlineMark> = emptyList(),
    /** True for a run made from `<br>`. */
    val isHardBreak: Boolean = false,
) {
    companion object {
        private val whitespace = Regex("[ \\t\\n\\u000C\\r]+")

        /** The display runs of a block's inline content. */
        fun runs(content: List<NoteInline>): List<InlineRun> {
            val raw = mutableListOf<InlineRun>()
            flatten(content, emptyList(), raw)

            val result = mutableListOf<InlineRun>()
            // True at the start of the block, after a hard break, and after text that ended
            // in a collapsed space: a leading space there is dropped.
            var dropLeadingSpace = true
            for (run in raw) {
                if (run.isHardBreak) {
                    result += run
                    dropLeadingSpace = true
                    continue
                }
                var text = run.text.replace(whitespace, " ")
                if (dropLeadingSpace) text = text.removePrefix(" ")
                if (text.isEmpty()) continue
                dropLeadingSpace = text.endsWith(' ')
                result += run.copy(text = text)
            }
            // A trailing space at the end of the block is dropped.
            val last = result.lastOrNull()
            if (last != null && !last.isHardBreak && last.text.endsWith(' ')) {
                result.removeAt(result.lastIndex)
                if (last.text.length > 1) result += last.copy(text = last.text.dropLast(1))
            }
            return result
        }

        /** The block's display text with marks ignored; a hard break is "\n". */
        fun plainText(content: List<NoteInline>): String = runs(content).joinToString("") { it.text }

        private fun flatten(content: List<NoteInline>, marks: List<InlineMark>, into: MutableList<InlineRun>) {
            for (node in content) {
                when (node) {
                    is NoteInline.Text -> into += InlineRun(node.text, marks)
                    is NoteInline.HardBreak -> into += InlineRun("\n", marks, isHardBreak = true)
                    is NoteInline.Element -> flatten(node.content, marks + node.mark, into)
                }
            }
        }
    }
}
