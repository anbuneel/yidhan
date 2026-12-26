package android.print

// In Android's package because the callbacks' constructors are private to it.

/** What a print adapter answered to one layout, as the system hears it. */
class LayoutAnswer : PrintDocumentAdapter.LayoutResultCallback() {
    val answers = mutableListOf<String>()
    var info: PrintDocumentInfo? = null

    override fun onLayoutFinished(info: PrintDocumentInfo, changed: Boolean) {
        this.info = info
        answers += "finished, changed $changed"
    }

    override fun onLayoutFailed(error: CharSequence?) { answers += "failed" }
    override fun onLayoutCancelled() { answers += "cancelled" }
}

/** What it answered to one write. */
class WriteAnswer : PrintDocumentAdapter.WriteResultCallback() {
    val answers = mutableListOf<String>()

    override fun onWriteFinished(pages: Array<out PageRange>) { answers += "finished ${pages.toList() == listOf(PageRange.ALL_PAGES)}" }
    override fun onWriteFailed(error: CharSequence?) { answers += "failed" }
    override fun onWriteCancelled() { answers += "cancelled" }
}
