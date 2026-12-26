package com.yidhan.app.theme

import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import com.yidhan.app.R

/**
 * The words you press or scan (`DESIGN.md`, iOS, Type). Headings and the writer's words are
 * the serif, `ReadingFonts.serif`.
 */
object AppFonts {
    /** Commissioner. Semibold stands in for the web's 500 on controls. */
    val sans = FontFamily(
        Font(R.font.commissioner_regular),
        Font(R.font.commissioner_semi_bold, FontWeight.SemiBold),
    )
}
