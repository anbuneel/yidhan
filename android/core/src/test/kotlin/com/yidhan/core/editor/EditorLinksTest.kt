package com.yidhan.core.editor

import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.EditableMark.BOLD
import com.yidhan.core.notehtml.EditableMark.CODE
import com.yidhan.core.notehtml.EditableMark.HIGHLIGHT
import com.yidhan.core.notehtml.EditableMark.STRIKE
import com.yidhan.core.notehtml.EditableMark.UNDERLINE
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Links and the marks of K8-3, where the web's corpus has no case. Where nothing should happen comes first. */
class EditorLinksTest {
    private val url = "https://a.example"
    private fun a(text: String, href: String = url) = "<a target=\"_blank\" rel=\"noopener noreferrer\" href=\"$href\">$text</a>"
    private fun Typist.mark(mark: EditableMark) = run { toggleMark(mark, selection) }

    @Test
    fun `opening a note with links, and moving through it, changes nothing`() {
        // An address typed as plain text stays plain until someone types after it.
        val html = "<p>see example.com ${a("one")}${a("two", "/x")}&nbsp;</p><h2><code>c</code></h2>"
        val typist = Typist(html)
        for (at in 0..typist.buffer.text.length) typist.at(at).run { linkTarget(typist.selection) }
        assertEquals(EditorSave.Unchanged, typist.session.takeSave())
        assertFalse(typist.engine.canUndo)
    }

    @Test
    fun `an address that may not be stored makes no link`() {
        val typist = Typist("<p>one</p>").select(0, 3)
        val target = typist.engine.linkTarget(typist.selection)
        for (address in listOf("javascript:alert(1)", "", " $url", "data:text/html,x")) assertEquals(target.selection, typist.engine.applyLink(address, target))
        assertEquals("<p>one</p>", typist.html)
        assertFalse(typist.engine.canUndo)
    }

    @Test
    fun `text that is no address, or is code, or is in a link already, does not become a link`() {
        for (text in listOf("e.g. ", "file.txt ", "1.2.3.4 ", "a.b ", "javascript:alert(1) ", "data:text/html,x ", "end.Then ", "x:y ", "@name ", "example.com", "\"example.com\" ")) {
            assertFalse("<a " in Typist("<p></p>").type(text).html, text)
        }
        assertEquals("<p><code>a.com </code></p>", Typist("<p></p>").mark(CODE).type("a.com ").html.replace("&nbsp;", " "))
        assertEquals("<p>${a("a.com")} x</p>", Typist("<p>${a("a.com")}</p>").at(5).type(" x").html)
        // Deleting is no reason to link the word before.
        assertEquals("<p>a.com </p>", Typist("<p>a.com xy</p>").at(8).backspace().backspace().html)
    }

    @Test
    fun `an undo takes back the word and its link, and no rule runs on it`() {
        val typist = Typist("<p></p>").type("a.com b")
        assertEquals("<p>${a("a.com", "http://a.com")} b</p>", typist.html)
        while (typist.engine.canUndo) typist.undo()
        assertEquals("<p></p>", typist.html)
        while (typist.engine.canRedo) typist.redo()
        assertEquals("<p>${a("a.com", "http://a.com")} b</p>", typist.html)
    }

    @Test
    fun `return and a hard break after an address link it, and leave the link`() {
        assertEquals("<p>${a("a.com", "http://a.com")}</p><p>x</p>", Typist("<p></p>").type("a.com\nx").html)
        assertEquals("<p>${a("a.com", "http://a.com")}<br>x</p>", Typist("<p></p>").type("a.com").hardBreak().type("x").html)
        assertEquals("<p>${a("ab")}</p><p>x${a("cd")}</p>", Typist("<p>${a("abcd")}</p>").at(2).type("\nx").html)
    }

    @Test
    fun `the dialog works on the whole link, or on the selection`() {
        val typist = Typist("<p>x${a("on<strong>e</strong>")}y</p>")
        fun target(from: Int, to: Int = from) = typist.engine.linkTarget(TextSelection(from, to))
        assertEquals(EditorLinkTarget(TextSelection(1, 4), url), target(2))
        assertEquals(EditorLinkTarget(TextSelection(1, 4), url), target(1))
        assertEquals(EditorLinkTarget(TextSelection(1, 4), url), target(4))
        assertEquals(EditorLinkTarget(TextSelection(0), null), target(0))
        assertEquals(EditorLinkTarget(TextSelection(0, 2), null), target(0, 2))
        assertEquals("<p>x${a("on<strong>e</strong>", "/new")}y</p>", typist.at(2).link("/new").html)
        assertEquals("<p>xon<strong>e</strong>y</p>", typist.at(2).link(null).html)
        assertEquals("<p>x${a("on<strong>e</strong>")}y</p>", typist.undo().undo().html)
    }

    @Test
    fun `an address goes in as text where nothing is selected, and typing after a space is plain`() {
        val typist = Typist("<h1>x</h1><p></p>").at(1).link("$url/")
        assertEquals("<h1>x${a("$url/", "$url/")}</h1><p></p>", typist.html)
        assertEquals(TextSelection(1 + url.length + 1), typist.selection)
        assertEquals("<h1>x${a("$url/", "$url/")} y</h1><p></p>", typist.type(" y").html)
        assertEquals("<h1>x</h1><p></p>", typist.undo().undo().undo().html)
    }

    @Test
    fun `code takes the place of the other marks, and takes none on`() {
        val typist = Typist("<p>${a("<strong>one</strong>")} two</p>").select(0, 3).mark(CODE)
        assertEquals("<p><code>one</code> two</p>", typist.html)
        assertEquals("<p><code>one</code><strong> two</strong></p>", typist.select(0, 7).mark(BOLD).html)
        assertEquals(setOf(BOLD), typist.engine.typingState(TextSelection(0, 7)).marks)
        assertEquals("<p><code>one</code><strong>${""} two</strong></p>".replace("<strong> two</strong>", a("<strong> two</strong>")), typist.select(0, 7).link(url).html)
        assertEquals("<p><code>one</code> two</p>", typist.undo().undo().html)
        // With a caret in code, another mark does not go on, for the next letter either.
        assertEquals("<p><code>oxne</code> two</p>", typist.at(1).mark(UNDERLINE).type("x").html)
    }

    @Test
    fun `marks are switched on for the next letter, and nest in the web's order`() {
        val typist = Typist("<p></p>").mark(HIGHLIGHT).mark(UNDERLINE).mark(STRIKE).type("a")
        assertEquals("<p><s><u><mark>a</mark></u></s></p>", typist.html)
        assertEquals(setOf(HIGHLIGHT, UNDERLINE, STRIKE), typist.engine.typingState(typist.selection).marks)
        assertNull(typist.engine.typingState(typist.selection).link)
        assertEquals("<p><s><u><mark>a</mark></u></s></p><p><s><u><mark>b</mark></u></s></p>", typist.type("\nb").html)
    }

    @Test
    fun `the right arrow leaves code and a link only at the end of a paragraph`() {
        val typist = Typist("<p>a<code>b</code></p><p>${a("c")}</p><p>d</p><p></p>")
        for (at in listOf(0, 1, 3, 5, 6, 7)) assertNull(typist.engine.exitMark(TextSelection(at)), "$at")
        assertNull(typist.engine.exitMark(TextSelection(1, 2)))
        assertEquals(3, typist.engine.exitMark(TextSelection(2)))
        assertEquals("<p>a<code>b</code> </p><p>${a("c")}</p><p>d</p><p></p>", typist.html)
        assertTrue(typist.engine.canUndo)
    }

    @Test
    fun `copied words keep their links and marks`() {
        val html = "<p>${a("one <s>two</s>")} <mark>three</mark></p>"
        val copied = Typist(html).select(0, 13)
        assertEquals("one two three", copied.engine.copy(copied.selection)!!.text)
        assertEquals(html, copied.copyTo(Typist("<p></p>"), 0).html)
    }
}
