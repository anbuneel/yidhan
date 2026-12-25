package com.yidhan.core.notehtml

/**
 * What a run's marks mean for display, combined. The app turns this into fonts and colours.
 *
 * Marks combine: a run inside `<a><em><strong>` is bold, italic and a link. Marks with no
 * style ([InlineMark.Kind.OTHER]) change nothing, so their text shows as plain text.
 */
data class InlineStyle(
    val isBold: Boolean = false,
    val isItalic: Boolean = false,
    val isUnderlined: Boolean = false,
    val isStruck: Boolean = false,
    val isCode: Boolean = false,
    val background: Background? = null,
    /**
     * The target to open, only when the innermost link's passes [LinkPolicy]. A link that does
     * not pass is plain text: no link colour, no underline, nothing to open.
     */
    val link: String? = null,
) {
    /** A run's background. Where two marks both paint one, the inner one wins. */
    enum class Background { HIGHLIGHT, CODE }

    companion object {
        /** The combined style of marks given outermost first, as [InlineRun.marks] holds them. */
        fun of(marks: List<InlineMark>): InlineStyle {
            val kinds = marks.map { it.kind }
            return InlineStyle(
                isBold = InlineMark.Kind.BOLD in kinds,
                isItalic = InlineMark.Kind.ITALIC in kinds,
                isUnderlined = InlineMark.Kind.UNDERLINE in kinds,
                isStruck = InlineMark.Kind.STRIKE in kinds,
                isCode = InlineMark.Kind.CODE in kinds,
                background = kinds.mapNotNull(::backgroundOf).lastOrNull(),
                link = marks.lastOrNull { it.kind == InlineMark.Kind.LINK }
                    ?.let { LinkPolicy.openable(it.attributes.valueOf("href")) },
            )
        }

        private fun backgroundOf(kind: InlineMark.Kind): Background? = when (kind) {
            InlineMark.Kind.HIGHLIGHT -> Background.HIGHLIGHT
            InlineMark.Kind.CODE -> Background.CODE
            else -> null
        }
    }
}

/** This run's marks, combined. */
val InlineRun.style: InlineStyle get() = InlineStyle.of(marks)
