package com.yidhan.app.editor

import android.util.Log
import android.view.inputmethod.*

/** Temporary. */
class TmpLog(val t: InputConnection) : InputConnectionWrapper(t, true) {
    private fun l(s: String) { Log.i("IC", s) }
    override fun setComposingText(a: CharSequence, b: Int) = l("setComposing $a").let { super.setComposingText(a, b) }
    override fun setComposingText(a: CharSequence, b: Int, c: TextAttribute?) = l("setComposing+ $a").let { super.setComposingText(a, b, c) }
    override fun commitText(a: CharSequence, b: Int) = l("commit '$a'").let { super.commitText(a, b) }
    override fun commitText(a: CharSequence, b: Int, c: TextAttribute?) = l("commit+ '$a'").let { super.commitText(a, b, c) }
    override fun setComposingRegion(a: Int, b: Int) = l("region $a $b").let { super.setComposingRegion(a, b) }
    override fun setComposingRegion(a: Int, b: Int, c: TextAttribute?) = l("region+ $a $b").let { super.setComposingRegion(a, b, c) }
    override fun finishComposingText() = l("finish").let { super.finishComposingText() }
    override fun deleteSurroundingText(a: Int, b: Int) = l("delete $a $b").let { super.deleteSurroundingText(a, b) }
    override fun replaceText(a: Int, b: Int, c: CharSequence, d: Int, e: TextAttribute?) = l("replace $a $b '$c'").let { super.replaceText(a, b, c, d, e) }
    override fun commitCorrection(c: CorrectionInfo?) = l("correction").let { super.commitCorrection(c) }
}
