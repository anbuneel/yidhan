package com.yidhan.app.renderer

import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.sp
import com.yidhan.app.R

/**
 * The faces and sizes of note text. The files are copies of `ios/Yidhan/Fonts/`, which
 * `ios/scripts/build-fonts.py` writes; `NoteFontsTest` fails if they differ. Sizes are the
 * iPhone's (`ReadingFonts.swift`), in sp, so the system font size scales them.
 */
object ReadingFonts {
    /** The writer's words. Bold is semibold, as on the web. */
    val serif = FontFamily(
        Font(R.font.piazzolla_regular),
        Font(R.font.piazzolla_italic, style = FontStyle.Italic),
        Font(R.font.piazzolla_semi_bold, FontWeight.SemiBold),
        Font(R.font.piazzolla_semi_bold_italic, FontWeight.SemiBold, FontStyle.Italic),
    )

    /** Code. Its bold file is declared semibold, so one weight means bold in both families. */
    val mono = FontFamily(
        Font(R.font.courier_prime_regular),
        Font(R.font.courier_prime_italic, style = FontStyle.Italic),
        Font(R.font.courier_prime_bold, FontWeight.SemiBold),
        Font(R.font.courier_prime_bold_italic, FontWeight.SemiBold, FontStyle.Italic),
    )

    /** Note text, and 1em for the margins between blocks. */
    val bodySize: TextUnit = 17.sp
}
