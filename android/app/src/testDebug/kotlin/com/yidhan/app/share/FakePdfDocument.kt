package com.yidhan.app.share

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.pdf.PdfDocument
import java.io.OutputStream
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.util.ReflectionHelpers
import org.robolectric.util.ReflectionHelpers.ClassParameter

/**
 * Robolectric has no PDF writer. This one draws each page to a bitmap and writes `%PDF` and the
 * page count, so the way the bytes go is tested here. The real PDF is checked on a phone.
 */
@Implements(PdfDocument::class)
class FakePdfDocument {
    private var pages = 0

    @Implementation
    fun startPage(info: PdfDocument.PageInfo): PdfDocument.Page {
        val canvas = Canvas(Bitmap.createBitmap(info.pageWidth, info.pageHeight, Bitmap.Config.ARGB_8888))
        return ReflectionHelpers.callConstructor(
            PdfDocument.Page::class.java, ClassParameter.from(Canvas::class.java, canvas), ClassParameter.from(PdfDocument.PageInfo::class.java, info),
        )
    }

    @Implementation
    fun finishPage(@Suppress("UNUSED_PARAMETER") page: PdfDocument.Page) {
        pages++
    }

    @Implementation
    fun writeTo(out: OutputStream) = out.write("%PDF $pages pages".toByteArray())

    @Implementation
    fun close() = Unit
}
