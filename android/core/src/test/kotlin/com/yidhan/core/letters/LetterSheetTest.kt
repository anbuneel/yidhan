package com.yidhan.core.letters

import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.hex
import com.yidhan.core.letters.LetterServerException.Failure
import com.yidhan.core.letters.LetterSheet.Phase
import com.yidhan.core.session.Gate
import com.yidhan.core.session.VaultKeyHolder
import com.yidhan.core.store.fakeKey
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.ownUser
import java.net.URI
import java.time.Duration
import java.time.Instant
import java.time.ZoneOffset
import java.util.Locale
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.runBlocking

private const val TITLE = "Fake letter title"
private const val HTML = "<p>Fake words, <strong>kept as stored</strong></p>"

/** The sheet over a table in memory. Where a letter must not be made, shown or leaked comes first. */
class LetterSheetTest {
    private var time = Instant.parse("2027-01-15T08:00:00.250Z")
    private val server = FakeLetterServer { time }
    private val holder = VaultKeyHolder().apply { hold(fakeKey(), ownUser) }
    private val scope = CoroutineScope(Dispatchers.Unconfined)
    private val note = LetterSource(TITLE, HTML, listOf(LetterTag("letters", "plum"), LetterTag("quiet", "sage")), "hash-1")

    /** What the note is just now. */
    private var source: LetterSourceRead = LetterSourceRead.Ready(note)
    private val made = mutableListOf<NewLetter>()

    private fun sheet() = LetterSheet(noteOne, server, { source }, holder, scope, { time }, { payload -> LetterCipher.create(payload).also { made += it } })
    private fun Job?.done() = runBlocking { assertNotNull(this@done).join() }
    private fun opened() = sheet().apply { load().done() }
    private val LetterSheet.now get() = state.value

    /** A sheet that has just made a letter. */
    private fun shared(expiry: LetterExpiry = LetterExpiry.STANDARD) = opened().apply {
        setExpiry(expiry)
        create().done()
        assertNotNull(now.link)
    }

    private fun refuse(refusal: LetterRefusal) {
        source = LetterSourceRead.Refused(refusal)
    }

    /** The next request of this name fails so, before it is done or after. */
    private fun fail(name: String, failure: Failure, isDone: Boolean = false) {
        var isDue = true
        val trouble: suspend (String) -> Unit = {
            if (isDue && it == name) {
                isDue = false
                throw LetterServerException(failure)
            }
        }
        if (isDone) server.after = trouble else server.before = trouble
    }

    private fun parse(link: String) = assertNotNull(LetterLink.parse(URI(link).rawPath, URI(link).rawFragment))

    /** What the public reads with [link], or null when it opens nothing. */
    private fun open(link: String): LetterPayload? {
        val parts = parse(link)
        val row = server.rows.values.firstOrNull { it.token == parts.token.value && it.stoppedAt == null && it.expiresAt > time } ?: return null
        return LetterCipher.decrypt(row.encrypted, parts.token, parts.key)
    }

    // The key and the link

    @Test
    fun `the key is in the link and nowhere else, and only until the sheet closes`() {
        val states = mutableListOf<LetterSheet.State>()
        val sheet = opened().apply { setIncludesTitle(true) }
        // While the write is out, too.
        server.before = { states += sheet.now }
        sheet.create().done()
        val link = assertNotNull(sheet.now.link)
        states += sheet.now
        val key = parse(link).key.withBytes { it.copyOf() }
        assertTrue(made.single().key.isWiped)
        assertFalse(sheet.holdsKey)

        val token = parse(link).token.value
        val spellings = listOf(Base64.encodeUrl(key), Base64.encode(key).trimEnd('='), key.hex(), key.contentToString(), "#k=")
        val row = server.rows.getValue(noteOne)
        val sent = server.sent.map { "${it.token.value} ${it.encrypted.ciphertext} ${it.encrypted.iv} ${it.expiresAt}" }
        for (text in sent + row.toString()) for (spelling in spellings) assertFalse(spelling in text, text)
        // What a log line or an error report would print has not even the token.
        val stored = runBlocking { server.letter(noteOne) }
        val source = source as LetterSourceRead.Ready
        for (printed in states + listOf(sheet, stored, server.sent.single(), source, source.source, made.single())) {
            for (secret in spellings + listOf(token, TITLE, "Fake words")) assertFalse(secret in printed.toString(), printed.toString())
        }
        for (failure in Failure.entries) assertEquals(failure.name, LetterServerException(failure).message)

        sheet.close()
        assertNull(sheet.now.link)
        assertEquals(Phase.CLOSED, sheet.now.phase)
    }

    @Test
    fun `a lock drops the link and the key at once, and an answer that comes later changes nothing`() {
        val sheet = shared()
        val gate = Gate()
        server.before = { if (it == "replace") gate.pass() }
        val running = sheet.create()
        assertTrue(sheet.holdsKey)
        holder.clear()
        assertEquals(LetterSheet.State(Phase.CLOSED), sheet.now)
        assertFalse(sheet.holdsKey)
        assertTrue(made.all { it.key.isWiped })
        val before = server.requests.size
        gate.open()
        running.done()
        assertNull(sheet.load())
        assertNull(sheet.create())
        assertNull(sheet.stop())
        assertNull(sheet.changeExpiry(LetterExpiry.ONE_DAY))
        sheet.noteChanged()
        sheet.setIncludesTitle(true)
        assertEquals(LetterSheet.State(Phase.CLOSED), sheet.now)
        assertEquals(before, server.requests.size)
    }

    @Test
    fun `a letter that was being stopped is stopped, though a lock closes the sheet`() {
        val sheet = shared()
        val link = assertNotNull(sheet.now.link)
        val gate = Gate()
        server.before = { if (it == "stop") gate.pass() }
        val running = sheet.stop()
        holder.clear()
        gate.open()
        running.done()
        assertNull(open(link))
        assertEquals("stop", server.requests.last())
        assertEquals(Phase.CLOSED, sheet.now.phase)
    }

    @Test
    fun `a sheet made after a lock is closed`() {
        holder.clear()
        val sheet = sheet()
        assertEquals(Phase.CLOSED, sheet.now.phase)
        assertNull(sheet.load())
        assertEquals(emptyList(), server.requests)
    }

    // Notes that may not be shared

    @Test
    fun `a note that is closed, gone, empty or another account's asks the server nothing`() {
        for (refusal in LetterRefusal.entries.filter { it.blocksReading }) {
            refuse(refusal)
            val sheet = sheet()
            assertNull(sheet.load())
            assertEquals(Phase.REFUSED to refusal, sheet.now.phase to sheet.now.refusal)
            assertNull(sheet.create())
            assertNull(sheet.stop())
            assertEquals(emptyList(), server.requests)
        }
    }

    @Test
    fun `any other note that may not be shared gets no new letter, and the one it has can still be changed and stopped`() {
        for (refusal in LetterRefusal.entries.filterNot { it.blocksReading }) {
            source = LetterSourceRead.Ready(note)
            shared().close()
            refuse(refusal)
            server.requests.clear()
            val sheet = opened()
            assertEquals(refusal, sheet.now.refusal)
            assertNull(sheet.create())
            assertEquals(listOf("read"), server.requests.toList(), "$refusal")
            sheet.changeExpiry(LetterExpiry.ONE_DAY).done()
            assertEquals(LetterState.Live(time + Duration.ofDays(1)), sheet.now.letter)
            sheet.stop().done()
            assertEquals(LetterState.Stopped to LetterNotice.STOPPED, sheet.now.letter to sheet.now.notice)
            server.rows.clear()
        }
    }

    @Test
    fun `a note that may not be shared any more is not, though the sheet was open, and then may again`() {
        val sheet = opened()
        assertNull(sheet.now.refusal)
        refuse(LetterRefusal.NOT_SYNCED)
        assertNull(sheet.create())
        assertEquals(LetterRefusal.NOT_SYNCED, sheet.now.refusal)
        source = LetterSourceRead.Ready(note)
        sheet.noteChanged()
        assertNull(sheet.now.refusal)

        // Changes while something runs count too.
        val gate = Gate()
        server.before = { if (it == "insert") gate.pass() }
        val running = sheet.create()
        refuse(LetterRefusal.IN_TRASH)
        sheet.noteChanged()
        gate.open()
        running.done()
        assertEquals(LetterRefusal.IN_TRASH, sheet.now.refusal)

        refuse(LetterRefusal.MISSING)
        sheet.noteChanged()
        assertEquals(Phase.REFUSED, sheet.now.phase)
        source = LetterSourceRead.Ready(note)
        sheet.noteChanged()
        assertEquals(Phase.READY, sheet.now.phase)
        assertEquals(1, server.writes.size)
    }

    // Twice, late and lost

    @Test
    fun `two taps read once and write once`() {
        val gate = Gate()
        server.before = { if (it == "read") gate.pass() }
        val sheet = sheet()
        val loading = sheet.load()
        assertNull(sheet.load())
        assertNull(sheet.create())
        gate.open()
        loading.done()

        val second = Gate()
        server.before = { if (it == "insert") second.pass() }
        val creating = sheet.create()
        assertTrue(sheet.now.phase.isWriting)
        assertNull(sheet.create())
        assertNull(sheet.stop())
        assertNull(sheet.changeExpiry(LetterExpiry.ONE_DAY))
        sheet.setExpiry(LetterExpiry.THIRTY_DAYS)
        second.open()
        creating.done()
        assertEquals(listOf("read", "insert", "read"), server.requests.toList())
        assertEquals(LetterExpiry.SEVEN_DAYS, sheet.now.expiry)
    }

    @Test
    fun `a letter whose answer was lost is found again, with one key in play`() {
        // A read that is refused says nothing about the write before it.
        for ((lost, failure) in listOf("insert" to Failure.NO_ANSWER, "insert" to Failure.UNCLEAR, "read" to Failure.NO_ANSWER, "read" to Failure.REFUSED)) {
            val sheet = opened()
            made.clear()
            server.tokens.clear()
            fail(lost, failure, isDone = true)
            sheet.create().done()
            assertEquals(if (failure == Failure.NO_ANSWER) LetterProblem.OFFLINE else LetterProblem.NOT_CREATED, sheet.now.problem)
            assertNull(sheet.now.link)
            assertTrue(sheet.now.isUnsettled && sheet.holdsKey)
            // Its end is not changed while no one knows whether it is there.
            assertNull(sheet.changeExpiry(LetterExpiry.ONE_DAY))

            server.requests.clear()
            sheet.create().done()
            assertEquals(listOf("read"), server.requests.toList())
            assertEquals(TITLE, open(assertNotNull(sheet.now.link))?.title)
            assertEquals(LetterNotice.CREATED, sheet.now.notice)
            assertEquals(1, made.size)
            assertEquals(setOf(made.single().token.value), server.tokens)
            assertFalse(sheet.now.isUnsettled || sheet.holdsKey)
            server.rows.clear()
        }
    }

    @Test
    fun `a letter that never arrived is sent again, and a changed note or time makes another`() {
        val sheet = opened()
        fail("insert", Failure.NO_ANSWER)
        sheet.create().done()
        sheet.create().done()
        assertEquals(1, made.size)
        assertEquals(1, server.tokens.size)

        // The write was done. What the reader wants now is another letter, over that one.
        fail("replace", Failure.NO_ANSWER, isDone = true)
        sheet.create().done()
        source = LetterSourceRead.Ready(LetterSource(TITLE, HTML, listOf(LetterTag("renamed", "plum")), "hash-1"))
        sheet.create().done()
        assertNull(sheet.now.problem)
        assertEquals(listOf("renamed"), open(assertNotNull(sheet.now.link))?.tags?.map { it.name })

        fail("replace", Failure.NO_ANSWER, isDone = true)
        sheet.create().done()
        sheet.setExpiry(LetterExpiry.ONE_DAY)
        sheet.create().done()
        assertNull(sheet.now.problem)
        assertEquals(LetterState.Live(time + Duration.ofDays(1)), sheet.now.letter)
        assertNotNull(open(sheet.now.link!!))
        assertEquals(5, made.size)
        assertTrue(made.all { it.key.isWiped })
    }

    @Test
    fun `a refusal is shown plainly, and nothing is tried again by itself`() {
        for ((failure, problem) in listOf(
            Failure.REFUSED to LetterProblem.NOT_CREATED, Failure.SESSION_ENDED to LetterProblem.SESSION_ENDED, Failure.TOO_LONG to LetterProblem.NOT_CREATED,
        )) {
            val sheet = opened()
            server.requests.clear()
            fail("insert", failure)
            sheet.create().done()
            assertEquals(problem, sheet.now.problem)
            assertEquals(listOf("insert"), server.requests.toList())
            assertFalse(sheet.holdsKey || sheet.now.isUnsettled)
        }
        fail("read", Failure.NO_ANSWER)
        val sheet = opened()
        assertEquals(Phase.NOT_LOADED to LetterProblem.OFFLINE, sheet.now.phase to sheet.now.problem)
        assertNull(sheet.create())
        sheet.load().done()
        assertEquals(Phase.READY to null, sheet.now.phase to sheet.now.problem)
    }

    // The clock

    @Test
    fun `thirty days with the phone's clock ahead says so, and seven days work`() {
        server.now = { time - Duration.ofHours(1) }
        val sheet = opened().apply { setExpiry(LetterExpiry.THIRTY_DAYS) }
        sheet.create().done()
        assertEquals(LetterProblem.CLOCK_AHEAD, sheet.now.problem)
        assertEquals(listOf("read", "insert"), server.requests.toList())
        assertEquals(emptyMap(), server.rows)
        sheet.setExpiry(LetterExpiry.SEVEN_DAYS)
        sheet.create().done()
        val link = assertNotNull(sheet.now.link)
        sheet.changeExpiry(LetterExpiry.THIRTY_DAYS).done()
        assertEquals(LetterProblem.CLOCK_AHEAD, sheet.now.problem)
        // The letter is as it was, and the choice shows that.
        assertEquals(LetterExpiry.SEVEN_DAYS to link, sheet.now.expiry to sheet.now.link)
        assertEquals(LetterState.Live(time + Duration.ofDays(7)), sheet.now.letter)
    }

    @Test
    fun `every letter ends one, seven or thirty days from now`() {
        assertEquals(listOf(1, 7, 30), LetterExpiry.entries.map { it.days })
        for (expiry in LetterExpiry.entries) shared(expiry).close()
        assertEquals(LetterExpiry.entries.map { time + Duration.ofDays(it.days.toLong()) }, server.sent.map { it.expiresAt })
        fun covering(hours: Long) = LetterExpiry.covering(time + Duration.ofHours(hours), time)
        assertEquals(listOf(LetterExpiry.ONE_DAY, LetterExpiry.ONE_DAY, LetterExpiry.SEVEN_DAYS, LetterExpiry.SEVEN_DAYS), listOf(1L, 24, 25, 168).map(::covering))
        assertEquals(listOf(LetterExpiry.THIRTY_DAYS, LetterExpiry.THIRTY_DAYS), listOf(169L, 800).map(::covering))
    }

    // Another device

    @Test
    fun `another device's letter is shown and not written over, until the reader asks again`() {
        val sheet = opened()
        server.otherDeviceShares(noteOne)
        sheet.create().done()
        assertEquals(LetterProblem.CHANGED_ELSEWHERE, sheet.now.problem)
        assertEquals(listOf("insert"), server.writes)
        assertIs<LetterState.Live>(sheet.now.letter)
        assertNull(sheet.now.link)
        sheet.create().done()
        assertEquals(LetterNotice.REPLACED, sheet.now.notice)

        server.otherDeviceShares(noteOne)
        sheet.create().done()
        assertEquals(LetterProblem.CHANGED_ELSEWHERE, sheet.now.problem)
        // The link on screen opened the letter that is gone.
        assertNull(sheet.now.link)
        assertEquals("OtherDeviceToken000000", server.rows.getValue(noteOne).token)
        assertFalse(sheet.holdsKey)
    }

    @Test
    fun `a letter replaced right after it was made shows no link`() {
        val sheet = opened()
        server.after = { if (it == "insert") server.otherDeviceShares(noteOne) }
        sheet.create().done()
        assertEquals(LetterProblem.CHANGED_ELSEWHERE, sheet.now.problem)
        assertNull(sheet.now.link)
        assertFalse(sheet.holdsKey)
    }

    @Test
    fun `stopping leaves another device's newer letter alone, and is content with one stopped already`() {
        val sheet = shared()
        server.otherDeviceShares(noteOne)
        sheet.stop().done()
        assertEquals(LetterProblem.CHANGED_ELSEWHERE, sheet.now.problem)
        assertNull(server.rows.getValue(noteOne).stoppedAt)
        assertNull(sheet.now.link)

        server.otherDeviceStops(noteOne)
        val stoppedAt = server.rows.getValue(noteOne).stoppedAt
        time += Duration.ofHours(1)
        sheet.stop().done()
        assertEquals(LetterState.Stopped to LetterNotice.STOPPED, sheet.now.letter to sheet.now.notice)
        assertEquals(stoppedAt, server.rows.getValue(noteOne).stoppedAt)
        assertNull(sheet.stop())
    }

    @Test
    fun `an old sheet does not bring a stopped, expired or replaced letter back`() {
        for ((change, problem) in listOf<Pair<() -> Unit, LetterProblem>>(
            { server.otherDeviceStops(noteOne) } to LetterProblem.EXPIRY_NOT_CHANGED,
            { server.expire(noteOne) } to LetterProblem.EXPIRY_NOT_CHANGED,
            { server.otherDeviceShares(noteOne) } to LetterProblem.CHANGED_ELSEWHERE,
        )) {
            val sheet = shared()
            change()
            val before = server.rows.toMap()
            sheet.changeExpiry(LetterExpiry.THIRTY_DAYS).done()
            assertEquals(problem, sheet.now.problem)
            assertNull(sheet.now.link)
            assertEquals(before, server.rows)
            sheet.close()
            server.rows.clear()
        }
        // One that expires while the sheet is open is asked for no more.
        val sheet = shared(LetterExpiry.ONE_DAY)
        time += Duration.ofDays(1)
        assertNull(sheet.stop())
        assertEquals(LetterState.Expired(time) to null, sheet.now.letter to sheet.now.link)
        assertNull(sheet.changeExpiry(LetterExpiry.ONE_DAY))
    }

    // Where it works

    @Test
    fun `a letter holds the note as stored, and opens with its link only`() {
        val sheet = opened().apply { setIncludesTitle(true) }
        sheet.create().done()
        val link = assertNotNull(sheet.now.link)
        assertTrue(Regex("https://yidhan\\.vercel\\.app/s/[A-Za-z0-9_-]{22}/fake-letter-title#k=[A-Za-z0-9_-]{43}").matches(link))
        assertEquals(LetterPayload(TITLE, HTML, note.tags, time), open(link))
        assertEquals(LetterState.Live(time + Duration.ofDays(7)) to LetterNotice.CREATED, sheet.now.letter to sheet.now.notice)
        assertEquals(listOf("read", "insert", "read"), server.requests.toList())
        assertEquals("", URI(shared().now.link!!).path.removePrefix("/s/").drop(22))
    }

    @Test
    fun `sharing again replaces a live, stopped or expired letter, and the old link stops`() {
        for (change in listOf({}, { server.otherDeviceStops(noteOne) }, { server.expire(noteOne) })) {
            val old = shared().run { assertNotNull(now.link).also { close() } }
            change()
            val sheet = opened()
            val wasLive = sheet.now.letter is LetterState.Live
            sheet.create().done()
            val new = assertNotNull(sheet.now.link)
            assertEquals(if (wasLive) LetterNotice.REPLACED else LetterNotice.CREATED, sheet.now.notice)
            assertNull(open(old))
            assertEquals(TITLE, open(new)?.title)
            assertEquals(1, server.rows.size)
            val (oldParts, newParts) = parse(old) to parse(new)
            assertNotEquals(oldParts.key.fragmentText(), newParts.key.fragmentText())
            assertFailsWith<LetterException> { LetterCipher.decrypt(server.rows.getValue(noteOne).encrypted, newParts.token, oldParts.key) }
        }
    }

    @Test
    fun `a new end keeps the link, and the same choice again starts the days again`() {
        val sheet = shared()
        val link = assertNotNull(sheet.now.link)
        for (expiry in listOf(LetterExpiry.THIRTY_DAYS, LetterExpiry.ONE_DAY, LetterExpiry.ONE_DAY)) {
            time += Duration.ofHours(5)
            sheet.changeExpiry(expiry).done()
            assertEquals(LetterState.Live(time + Duration.ofDays(expiry.days.toLong())), sheet.now.letter)
            assertEquals(Triple(link, expiry, LetterNotice.CREATED), sheet.now.run { Triple(this.link, this.expiry, notice) })
            assertNotNull(open(link))
        }
        fail("expiry", Failure.NO_ANSWER)
        sheet.changeExpiry(LetterExpiry.THIRTY_DAYS).done()
        assertEquals(LetterProblem.OFFLINE to LetterExpiry.ONE_DAY, sheet.now.problem to sheet.now.expiry)
        sheet.close()
        // Without its link, the letter still says when it ends.
        assertEquals(LetterExpiry.ONE_DAY, opened().now.expiry)
    }

    @Test
    fun `the words say what became of the last letter`() {
        fun past(state: LetterState) = LetterCopy.past(state, ZoneOffset.UTC, Locale.US)
        assertNull(past(LetterState.None))
        assertNull(past(LetterState.Live(time)))
        assertEquals("The last letter expired on Jan 15, 2027. Its link no longer works.", past(LetterState.Expired(time)))
        assertEquals("Expires: Jan 15, 2027", LetterCopy.expires(time, ZoneOffset.UTC, Locale.US))
        // None of them has room for a token, a key or what the server said.
        for (text in LetterProblem.entries.map(LetterCopy::problem) + LetterRefusal.entries.map(LetterCopy::refusal)) assertTrue(text.endsWith("."))
    }
}
