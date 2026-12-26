// Ported from linkifyjs 4.4.0 (https://github.com/nfrasser/linkifyjs), MIT licence.
// The licence is in the app, in assets/licenses/linkifyjs-MIT.txt.
//
// Copyright (c) 2024 Nick Frasser
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.

package com.yidhan.core.editor

import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.editor.LinkToken.*

/**
 * linkifyjs 4.4.0's scanner and parser, which the web's editor runs through Tiptap's Link: Android
 * must link by itself exactly what the web links. The twin of the iPhone's Linkify.swift.
 *
 * - The scanner cuts text into tokens (a word, a top-level domain, a number, a dot).
 * - The parser groups the tokens into web addresses, email addresses, line ends and plain text.
 *
 * Both are state machines that keep the longest run that ends in an accepting state. They are built
 * with linkify's own steps in linkify's order, and the order matters: `tt` copies the state an input
 * already leads to. `LinkifyTest` replays what linkify returns (`scripts/linkify-vectors.mjs`).
 */
internal object Linkify {
    enum class Kind { URL, EMAIL, TEXT, NL }

    /** One piece of the text, from [start] until [end]. */
    data class Match(val kind: Kind, val value: String, val href: String, val start: Int, val end: Int) {
        val isLink: Boolean get() = kind == Kind.URL || kind == Kind.EMAIL
    }

    /** All of [text], in order: links and what is between them. */
    fun tokenize(text: String): List<Match> {
        val tokens = scan(text)
        return parse(tokens).map { (kind, range) ->
            val start = tokens[range.first].start
            val end = tokens[range.last].end
            val value = text.substring(start, end)
            val hasScheme = range.first < range.last && tokens[range.first].token != LOCALHOST && tokens[range.first + 1].token == COLON
            val href = when (kind) {
                Kind.URL -> if (hasScheme) value else "http://$value"
                Kind.EMAIL -> "mailto:$value"
                Kind.TEXT, Kind.NL -> value
            }
            Match(kind, value, href, start, end)
        }
    }

    /** The links in [text]. */
    fun find(text: String): List<Match> = if (canHoldLink(text)) tokenize(text).filter { it.isLink } else emptyList()

    /** False for most words, so that typing does not build and run the machines for each one. */
    fun canHoldLink(text: String): Boolean = text.any { it == '.' || it == ':' || it == '@' } || text.contains("localhost", ignoreCase = true)

    // The machines

    private class State<K, T>(var accepts: T? = null) {
        val exact = HashMap<K, State<K, T>>()

        /** Tried in order when no exact step fits. One with no state is passed over. */
        val classes = mutableListOf<Pair<CharClass, State<K, T>?>>()
        var otherwise: State<K, T>? = null

        fun go(key: K): State<K, T>? {
            exact[key]?.let { return it }
            if (key is Int) for ((kind, next) in classes) if (next != null && kind.holds(key)) return next
            return otherwise
        }

        /** A step to a state there is. */
        fun tt(key: K, next: State<K, T>) = next.also { exact[key] = it }

        /** A step to a new state, copied from where [key] leads now. */
        fun tt(key: K, onCopied: (T) -> Unit = {}): State<K, T> {
            val next = State<K, T>()
            go(key)?.let { from ->
                next.exact += from.exact
                next.classes += from.classes
                next.otherwise = from.otherwise
                next.accepts = from.accepts?.also(onCopied)
            }
            return tt(key, next)
        }

        fun ta(keys: Collection<K>, next: State<K, T>) = keys.forEach { tt(it, next) }
        fun tr(kind: CharClass, next: State<K, T> = State()) = next.also { classes += kind to it }
    }

    /** The scanner's regular expressions, for one code point whose A to Z is in lower case. */
    private enum class CharClass(val holds: (Int) -> Boolean) {
        ASCII_LETTER({ it in 'a'.code..'z'.code }),
        LETTER(Character::isLetter),
        DIGIT({ it in '0'.code..'9'.code }),
        SPACE({ it <= 0xFFFF && NoteValidation.isEcmaScriptWhitespace(it.toChar()) }),
        EMOJI(::isEmoji),
    }

    private enum class Group { NUMERIC, ASCII, ALPHA, ASCIINUMERIC, ALPHANUMERIC, DOMAIN, EMOJI, SCHEME, SLASHSCHEME, WHITESPACE, TLD, UTLD }

    /** The groups linkify files tokens under. A group brings those it is part of. */
    private class Groups {
        private val tokens = Group.entries.associateWith { linkedSetOf<LinkToken>() }

        operator fun get(group: Group): Set<LinkToken> = tokens.getValue(group)

        fun add(token: LinkToken, vararg groups: Group) {
            val all = groups.toMutableSet()
            if (Group.NUMERIC in all) all += listOf(Group.ASCIINUMERIC, Group.ALPHANUMERIC)
            if (Group.ASCII in all) all += listOf(Group.ASCIINUMERIC, Group.ALPHA)
            if (Group.ASCIINUMERIC in all || Group.ALPHA in all) all += Group.ALPHANUMERIC
            if (Group.ALPHANUMERIC in all || Group.EMOJI in all) all += Group.DOMAIN
            for (group in all) tokens.getValue(group) += token
        }

        /** A token that takes the place of [old] is also in the groups [old] is in. */
        fun replace(old: LinkToken, token: LinkToken) = add(token, *Group.entries.filter { old in this[it] }.toTypedArray())
    }

    private class Machines {
        private val groups = Groups()
        val scanner = scanner(groups)
        val parser = parser(groups)
    }

    private val machines by lazy(::Machines)

    /** linkify's `decodeTlds`: letters go down a tree, and a number ends a word and goes up that many. */
    internal fun decode(encoded: String): List<String> = buildList {
        val word = StringBuilder()
        var i = 0
        while (i < encoded.length) {
            if (encoded[i] !in '0'..'9') {
                word.append(encoded[i++])
                continue
            }
            add(word.toString())
            var up = 0
            while (i < encoded.length && encoded[i] in '0'..'9') up = up * 10 + (encoded[i++] - '0')
            word.setLength(word.length - up)
        }
    }

    private fun scanner(groups: Groups): State<Int, LinkToken> {
        val start = State<Int, LinkToken>()
        for (token in LinkToken.entries) token.symbol?.let { start.tt(it.code).accepts = token }

        /** A state for one more character of [kind], which accepts [token]. */
        fun State<Int, LinkToken>.tr(kind: CharClass, token: LinkToken, group: Group): State<Int, LinkToken> {
            groups.add(token, group)
            return tr(kind, State(token))
        }

        val number = start.tr(CharClass.DIGIT, NUM, Group.NUMERIC)
        number.tr(CharClass.DIGIT, number)
        val asciiNumeric = number.tr(CharClass.ASCII_LETTER, ASCIINUMERICAL, Group.ASCIINUMERIC)
        val alphaNumeric = number.tr(CharClass.LETTER, ALPHANUMERICAL, Group.ALPHANUMERIC)

        val word = start.tr(CharClass.ASCII_LETTER, WORD, Group.ASCII)
        word.tr(CharClass.DIGIT, asciiNumeric)
        word.tr(CharClass.ASCII_LETTER, word)
        asciiNumeric.tr(CharClass.DIGIT, asciiNumeric)
        asciiNumeric.tr(CharClass.ASCII_LETTER, asciiNumeric)
        val otherWord = start.tr(CharClass.LETTER, UWORD, Group.ALPHA)
        otherWord.tr(CharClass.ASCII_LETTER)
        otherWord.tr(CharClass.DIGIT, alphaNumeric)
        otherWord.tr(CharClass.LETTER, otherWord)
        alphaNumeric.tr(CharClass.DIGIT, alphaNumeric)
        alphaNumeric.tr(CharClass.ASCII_LETTER)
        alphaNumeric.tr(CharClass.LETTER, alphaNumeric)

        // A line end is a token of its own. Other white space runs together.
        fun space(char: Char, token: LinkToken) = start.tt(char.code).also { it.accepts = token; groups.add(token, Group.WHITESPACE) }
        val lineEnd = space('\n', NL)
        val carriageReturn = space('\r', WS)
        val space = start.tr(CharClass.SPACE, WS, Group.WHITESPACE)
        start.tt(0xFFFC, space)
        carriageReturn.tt('\n'.code, lineEnd)
        carriageReturn.tt(0xFFFC, space)
        carriageReturn.tr(CharClass.SPACE, space)
        space.tt('\r'.code)
        space.tt('\n'.code)
        space.tr(CharClass.SPACE, space)
        space.tt(0xFFFC, space)

        // Emoji, joined by variation selectors and zero-width joiners.
        val emoji = start.tr(CharClass.EMOJI, LinkToken.EMOJI, Group.EMOJI)
        emoji.tt('#'.code)
        emoji.tr(CharClass.EMOJI, emoji)
        emoji.tt(0xFE0F, emoji)
        val joined = emoji.tt(0x200D)
        joined.tt('#'.code)
        joined.tr(CharClass.EMOJI, emoji)

        // Whole words: linkify's `fastts`. What is spelled on the way there is a plain word.
        val afterAscii = listOf(CharClass.ASCII_LETTER to word, CharClass.DIGIT to asciiNumeric)
        val afterOther = listOf(CharClass.ASCII_LETTER to null, CharClass.LETTER to otherWord, CharClass.DIGIT to alphaNumeric)
        fun spell(text: String, token: LinkToken, onTheWay: LinkToken, after: List<Pair<CharClass, State<Int, LinkToken>?>>) {
            val letters = text.codePoints().toArray()
            var state = start
            letters.forEachIndexed { i, letter ->
                val isLast = i == letters.lastIndex
                state = state.exact[letter]?.takeUnless { isLast }
                    ?: state.tt(letter, State<Int, LinkToken>(if (isLast) token else onTheWay).also { it.classes += after })
            }
        }
        for (name in decode(TLDS)) spell(name, LinkToken.TLD, WORD, afterAscii)
        for (name in decode(UTLDS)) spell(name, LinkToken.UTLD, UWORD, afterOther)
        groups.add(LinkToken.TLD, Group.TLD, Group.ASCII)
        groups.add(LinkToken.UTLD, Group.UTLD, Group.ALPHA)
        // The first two need only a colon after them, the others `://`.
        for (name in listOf("file", "mailto")) spell(name, LinkToken.SCHEME, WORD, afterAscii)
        for (name in listOf("http", "https", "ftp", "ftps")) spell(name, SLASH_SCHEME, WORD, afterAscii)
        groups.add(LinkToken.SCHEME, Group.SCHEME, Group.ASCII)
        groups.add(SLASH_SCHEME, Group.SLASHSCHEME, Group.ASCII)

        val local = "localhost".dropLast(1).fold(start) { state, letter -> state.tt(letter.code) }
        groups.add(LOCALHOST, Group.ASCII)
        local.tt('t'.code) { groups.replace(it, LOCALHOST) }.accepts = LOCALHOST

        start.otherwise = State(SYM)
        return start
    }

    private fun parser(groups: Groups): State<LinkToken, Kind> {
        fun state(accepts: Kind? = null) = State<LinkToken, Kind>(accepts)
        val names = groups[Group.DOMAIN]
        val topLevel = groups[Group.TLD] + groups[Group.UTLD]

        /** An address can end in these. */
        val inUrl = names + setOf(AMPERSAND, ASTERISK, AT, BACKSLASH, BACKTICK, CARET, DOLLAR, EQUALS, HYPHEN, NUM, PERCENT, PIPE, PLUS, POUND, SLASH, SYM, TILDE, UNDERSCORE)

        /** An address can hold these and not end in them. */
        val insideUrl = setOf(APOSTROPHE, COLON, COMMA, DOT, EXCLAMATION, PERCENT, QUERY, QUOTE, SEMI) + BRACKETS.flatMap { it.toList() }

        /** Before the `@` of an email address. */
        val inName = setOf(
            AMPERSAND, APOSTROPHE, ASTERISK, BACKSLASH, BACKTICK, CARET, DOLLAR, EQUALS, HYPHEN, OPENBRACE, CLOSEBRACE,
            PERCENT, PIPE, PLUS, POUND, QUERY, SLASH, SYM, TILDE, UNDERSCORE,
        )

        val start = state()
        val name = start.tt(TILDE)
        name.ta(inName, name)
        name.ta(names, name)
        val domain = state()
        val scheme = state()
        val slashScheme = state()
        start.ta(names, domain)
        start.ta(groups[Group.SCHEME], scheme)
        start.ta(groups[Group.SLASHSCHEME], slashScheme)

        domain.ta(inName, name)
        domain.ta(names, domain)
        val nameAt = domain.tt(AT)
        name.tt(AT, nameAt)
        scheme.tt(AT, nameAt)
        slashScheme.tt(AT, nameAt)
        val nameDot = name.tt(DOT)
        nameDot.ta(inName, name)
        nameDot.ta(names, name)
        val emailDomain = state()
        nameAt.ta(names, emailDomain)
        emailDomain.ta(names, emailDomain)
        val emailDot = emailDomain.tt(DOT)
        emailDot.ta(names, emailDomain)
        val email = state(Kind.EMAIL)
        emailDot.ta(topLevel, email)
        nameAt.tt(LOCALHOST, email)
        val emailHyphen = emailDomain.tt(HYPHEN)
        emailHyphen.tt(HYPHEN, emailHyphen)
        emailHyphen.ta(names, emailDomain)
        email.ta(names, emailDomain)
        email.tt(DOT, emailDot)
        email.tt(HYPHEN, emailHyphen)

        val domainHyphen = domain.tt(HYPHEN)
        val domainDot = domain.tt(DOT)
        domainHyphen.tt(HYPHEN, domainHyphen)
        domainHyphen.ta(names, domain)
        domainDot.ta(inName, name)
        domainDot.ta(names, domain)
        val host = state(Kind.URL)
        domainDot.ta(topLevel, host)
        host.ta(names, domain)
        host.ta(inName, name)
        host.tt(DOT, domainDot)
        host.tt(HYPHEN, domainHyphen)
        host.tt(AT, nameAt)
        val hostPort = state(Kind.URL)
        host.tt(COLON).ta(groups[Group.NUMERIC], hostPort)

        val url = state(Kind.URL)
        val inside = state()
        url.ta(inUrl, url)
        url.ta(insideUrl, inside)
        inside.ta(inUrl, url)
        inside.ta(insideUrl, inside)
        for (end in listOf(host, hostPort)) {
            end.tt(SLASH, url)
            end.tt(QUERY, inside)
            end.tt(POUND, url)
        }

        val schemeColon = scheme.tt(COLON)
        val afterSlashes = slashScheme.tt(COLON).tt(SLASH).tt(SLASH)
        for (word in listOf(scheme, slashScheme)) {
            word.ta(names, domain)
            word.tt(DOT, domainDot)
            word.tt(HYPHEN, domainHyphen)
        }
        schemeColon.ta(names, url)
        schemeColon.tt(SLASH, url)
        schemeColon.tt(QUERY, url)
        afterSlashes.ta(names, url)
        afterSlashes.ta(inUrl, url)
        afterSlashes.tt(SLASH, url)

        for ((open, close) in BRACKETS) {
            val opened = url.tt(open)
            inside.tt(open, opened)
            val within = state(Kind.URL)
            opened.ta(inUrl, within)
            val withinSymbols = state()
            opened.ta(insideUrl, withinSymbols)
            // The closing bracket stays in the address. Set last, so it wins.
            opened.tt(close, url)
            within.ta(inUrl, within)
            within.ta(insideUrl, withinSymbols)
            withinSymbols.ta(inUrl, within)
            withinSymbols.ta(insideUrl, withinSymbols)
            within.tt(close, url)
            withinSymbols.tt(close, url)
        }
        start.tt(LOCALHOST, host)
        start.tt(NL).accepts = Kind.NL
        return start
    }

    private val BRACKETS = listOf(
        OPENBRACE to CLOSEBRACE, OPENBRACKET to CLOSEBRACKET, OPENPAREN to CLOSEPAREN, OPENANGLEBRACKET to CLOSEANGLEBRACKET,
        FULLWIDTHLEFTPAREN to FULLWIDTHRIGHTPAREN, LEFTCORNERBRACKET to RIGHTCORNERBRACKET,
        LEFTWHITECORNERBRACKET to RIGHTWHITECORNERBRACKET, FULLWIDTHLESSTHAN to FULLWIDTHGREATERTHAN,
    )

    // Running them

    private class Token(val token: LinkToken, val start: Int, val end: Int)

    private fun scan(text: String): List<Token> = buildList {
        var start = 0
        while (start < text.length) {
            var state = machines.scanner
            var at = start
            var end = start
            var token = SYM
            while (at < text.length) {
                val char = text.codePointAt(at)
                state = state.go(if (char in 'A'.code..'Z'.code) char + 32 else char) ?: break
                at += Character.charCount(char)
                state.accepts?.let {
                    token = it
                    end = at
                }
            }
            add(Token(token, start, end))
            start = end
        }
    }

    /** linkify's parser `run`, which remembers the states that lead nowhere from a token, so `a.a.a.a…` takes no longer than it should. */
    private fun parse(tokens: List<Token>): List<Pair<Kind, IntRange>> = buildList {
        val dead = Array<MutableSet<State<LinkToken, Kind>>?>(tokens.size + 1) { null }
        var textStart = 0
        fun closeText(end: Int) {
            if (textStart < end) add(Kind.TEXT to (textStart until end))
        }
        var start = 0
        while (start < tokens.size) {
            var state = machines.parser
            var at = start
            var end = start
            var kind: Kind? = null
            val visited = mutableListOf<State<LinkToken, Kind>>()
            while (at < tokens.size) {
                state = state.go(tokens[at].token) ?: break
                at++
                val accepts = state.accepts
                if (accepts != null) {
                    kind = accepts
                    end = at
                    visited.clear()
                } else {
                    visited += state
                    if (dead[at]?.contains(state) == true) break
                }
            }
            visited.forEachIndexed { i, passed ->
                val place = at - visited.size + 1 + i
                (dead[place] ?: mutableSetOf<State<LinkToken, Kind>>().also { dead[place] = it }) += passed
            }
            if (kind == null) {
                start++
                continue
            }
            closeText(start)
            add(kind to (start until end))
            start = end
            textStart = end
        }
        closeText(tokens.size)
    }

    // The characters and names

    /** `\p{Emoji}`, which holds the digits, `#` and `*` too. Written out: Java 17 and Android 9 do not have it. */
    private val emoji: List<IntRange> by lazy {
        EMOJI_RANGES.split(' ').map { range -> range.substringBefore('-').toInt(16)..range.substringAfter('-').toInt(16) }
    }

    private fun isEmoji(char: Int): Boolean {
        val i = emoji.binarySearch { if (char < it.first) 1 else if (char > it.last) -1 else 0 }
        return i >= 0
    }

    private const val EMOJI_RANGES = "23 2a 30-39 a9 ae 203c 2049 2122 2139 2194-2199 21a9-21aa 231a-231b 2328 23cf 23e9-23f3 23f8-23fa 24c2 25aa-25ab 25b6 25c0 25fb-25fe " +
        "2600-2604 260e 2611 2614-2615 2618 261d 2620 2622-2623 2626 262a 262e-262f 2638-263a 2640 2642 2648-2653 265f-2660 2663 2665-2666 2668 267b " +
        "267e-267f 2692-2697 2699 269b-269c 26a0-26a1 26a7 26aa-26ab 26b0-26b1 26bd-26be 26c4-26c5 26c8 26ce-26cf 26d1 26d3-26d4 26e9-26ea 26f0-26f5 " +
        "26f7-26fa 26fd 2702 2705 2708-270d 270f 2712 2714 2716 271d 2721 2728 2733-2734 2744 2747 274c 274e 2753-2755 2757 2763-2764 2795-2797 27a1 " +
        "27b0 27bf 2934-2935 2b05-2b07 2b1b-2b1c 2b50 2b55 3030 303d 3297 3299 1f004 1f0cf 1f170-1f171 1f17e-1f17f 1f18e 1f191-1f19a 1f1e6-1f1ff " +
        "1f201-1f202 1f21a 1f22f 1f232-1f23a 1f250-1f251 1f300-1f321 1f324-1f393 1f396-1f397 1f399-1f39b 1f39e-1f3f0 1f3f3-1f3f5 1f3f7-1f4fd " +
        "1f4ff-1f53d 1f549-1f54e 1f550-1f567 1f56f-1f570 1f573-1f57a 1f587 1f58a-1f58d 1f590 1f595-1f596 1f5a4-1f5a5 1f5a8 1f5b1-1f5b2 1f5bc " +
        "1f5c2-1f5c4 1f5d1-1f5d3 1f5dc-1f5de 1f5e1 1f5e3 1f5e8 1f5ef 1f5f3 1f5fa-1f64f 1f680-1f6c5 1f6cb-1f6d2 1f6d5-1f6d8 1f6dc-1f6e5 1f6e9 " +
        "1f6eb-1f6ec 1f6f0 1f6f3-1f6fc 1f7e0-1f7eb 1f7f0 1f90c-1f93a 1f93c-1f945 1f947-1f9ff 1fa70-1fa7c 1fa80-1fa8a 1fa8e-1fac6 1fac8 1facd-1fadc " +
        "1fadf-1faea 1faef-1faf8"

    // `encodedTlds` and `encodedUtlds` of linkify.mjs 4.4.0, from https://data.iana.org/TLD/tlds-alpha-by-domain.txt.
    internal const val TLDS = "aaa1rp3bb0ott3vie4c1le2ogado5udhabi7c0ademy5centure6ountant0s9o1tor4d0s1ult4e0g1ro2tna4f0l1rica5g0akhan5ency5i0g1rbus3force5tel5kdn3l0ibaba4" +
        "pay4lfinanz6state5y2sace3tom5m0azon4ericanexpress7family11x2fam3ica3sterdam8nalytics7droid5quan4z2o0l2partments8p0le4q0uarelle8r0ab1mco4chi3" +
        "my2pa2t0e3s0da2ia2sociates9t0hleta5torney7u0ction5di0ble3o3spost5thor3o0s4w0s2x0a2z0ure5ba0by2idu3namex4d1k2r0celona5laycard4s5efoot5gains6s" +
        "eball5ketball8uhaus5yern5b0c1t1va3cg1n2d1e0ats2uty4er2rlin4st0buy5t2f1g1h0arti5i0ble3d1ke2ng0o3o1z2j1lack0friday9ockbuster8g1omberg7ue3m0s1w" +
        "2n0pparibas9o0ats3ehringer8fa2m1nd2o0k0ing5sch2tik2on4t1utique6x2r0adesco6idgestone9oadway5ker3ther5ussels7s1t1uild0ers6siness6y1zz3v1w1y1z0" +
        "h3ca0b1fe2l0l1vinklein9m0era3p2non3petown5ital0one8r0avan4ds2e0er0s4s2sa1e1h1ino4t0ering5holic7ba1n1re3c1d1enter4o1rn3f0a1d2g1h0anel2nel4rit" +
        "y4se2t2eap3intai5ristmas6ome4urch5i0priani6rcle4sco3tadel4i0c2y3k1l0aims4eaning6ick2nic1que6othing5ud3ub0med6m1n1o0ach3des3ffee4llege4ogne5m" +
        "0mbank4unity6pany2re3uter5sec4ndos3struction8ulting7tact3ractors9oking4l1p2rsica5untry4pon0s4rses6pa2r0edit0card4union9icket5own3s1uise0s6u0" +
        "isinella9v1w1x1y0mru3ou3z2dad1nce3ta1e1ing3sun4y2clk3ds2e0al0er2s3gree4livery5l1oitte5ta3mocrat6ntal2ist5si0gn4v2hl2iamonds6et2gital5rect0or" +
        "y7scount3ver5h2y2j1k1m1np2o0cs1tor4g1mains5t1wnload7rive4tv2ubai3pont4rban5vag2r2z2earth3t2c0o2deka3u0cation8e1g1mail3erck5nergy4gineer0ing9" +
        "terprises10pson4quipment8r0icsson6ni3s0q1tate5t1u0rovision8s2vents5xchange6pert3osed4ress5traspace10fage2il1rwinds6th3mily4n0s2rm0ers5shion4" +
        "t3edex3edback6rrari3ero6i0delity5o2lm2nal1nce1ial7re0stone6mdale6sh0ing5t0ness6j1k1lickr3ghts4r2orist4wers5y2m1o0o0d1tball6rd1ex2sale4um3und" +
        "ation8x2r0ee1senius7l1ogans4ntier7tr2ujitsu5n0d2rniture7tbol5yi3ga0l0lery3o1up4me0s3p1rden4y2b0iz3d0n2e0a1nt0ing5orge5f1g0ee3h1i0ft0s3ves2in" +
        "g5l0ass3e1obal2o4m0ail3bh2o1x2n1odaddy5ld0point6f2odyear5g0le4p1t1v2p1q1r0ainger5phics5tis4een3ipe3ocery4up4s1t1u0cci3ge2ide2tars5ru3w1y2hai" +
        "r2mburg5ngout5us3bo2dfc0bank7ealth0care8lp1sinki6re1mes5iphop4samitsu7tachi5v2k0t2m1n1ockey4ldings5iday5medepot5goods5s0ense7nda3rse3spital5" +
        "t0ing5t0els3mail5use3w2r1sbc3t1u0ghes5yatt3undai7ibm2cbc2e1u2d1e0ee3fm2kano4l1m0amat4db2mo0bilien9n0c1dustries8finiti5o2g1k1stitute6urance4e" +
        "4t0ernational10uit4vestments10o1piranga7q1r0ish4s0maili5t0anbul7t0au2v3jaguar4va3cb2e0ep2tzt3welry6io2ll2m0p2nj2o0bs1urg4t1y2p0morgan6rs3ueg" +
        "os6kaufen5ddi3e0rryhotels6properties14fh2g1h1i0a1ds2m1ndle4tchen5wi3m1n1oeln3matsu5sher5p0mg2n2r0d1ed3uokgroup8w1y0oto4z2la0caixa5mborghini8" +
        "er3nd0rover6xess5salle5t0ino3robe5w0yer5b1c1ds2ease3clerc5frak4gal2o2xus4gbt3i0dl2fe0insurance9style7ghting6ke2lly3mited4o2ncoln4k2ve1ing5k1" +
        "lc1p2oan0s3cker3us3l1ndon4tte1o3ve3pl0financial11r1s1t0d0a3u0ndbeck6xe1ury5v1y2ma0drid4if1son4keup4n0agement7go3p1rket0ing3s4riott5shalls7tt" +
        "el5ba2c0kinsey7d1e0d0ia3et2lbourne7me1orial6n0u2rck0msd7g1h1iami3crosoft7l1ni1t2t0subishi9k1l0b1s2m0a2n1o0bi0le4da2e1i1m1nash3ey2ster5rmon3t" +
        "gage6scow4to0rcycles9v0ie4p1q1r1s0d2t0n1r2u0seum3ic4v1w1x1y1z2na0b1goya4me2vy3ba2c1e0c1t0bank4flix4work5ustar5w0s2xt0direct7us4f0l2g0o2hk2i0" +
        "co2ke1on3nja3ssan1y5l1o0kia3rton4w0ruz3tv4p1r0a1w2tt2u1yc2z2obi1server7ffice5kinawa6layan0group9lo3m0ega4ne1g1l0ine5oo2pen3racle3nge4g0anic5" +
        "igins6saka4tsuka4t2vh3pa0ge2nasonic7ris2s1tners4s1y3y2ccw3e0t2f0izer5g1h0armacy6d1ilips5one2to0graphy6s4ysio5ics1tet2ures6d1n0g1k2oneer5zza4" +
        "k1l0ace2y0station9umbing5s3m1n0c2ohl2ker3litie5rn2st3r0axi3ess3ime3o0d0uctions8f1gressive8mo2perties3y5tection8u0dential9s1t1ub2w0c2y2qa1pon" +
        "3uebec3st5racing4dio4e0ad1lestate6tor2y4cipes5d0umbrella9hab3ise0n3t2liance6n0t0als5pair3ort3ublican8st0aurant8view0s5xroth6ich0ardli6oh3l1o" +
        "1p2o0cks3deo3gers4om3s0vp3u0gby3hr2n2w0e2yukyu6sa0arland6fe0ty4kura4le1on3msclub4ung5ndvik0coromant12ofi4p1rl2s1ve2xo3b0i1s2c0b1haeffler7mid" +
        "t4olarships8ol3ule3warz5ience5ot3d1e0arch3t2cure1ity6ek2lect4ner3rvices6ven3w1x0y3fr2g1h0angrila6rp3ell3ia1ksha5oes2p0ping5uji3w3i0lk2na1gle" +
        "s5te3j1k0i0n2y0pe4l0ing4m0art3ile4n0cf3o0ccer3ial4ftbank4ware6hu2lar2utions7ng1y2y2pa0ce3ort2t3r0l2s1t0ada2ples4r1tebank4farm7c0group6ockhol" +
        "m6rage3e3ream4udio2y3yle4u0cks3pplies3y2ort5rf1gery5zuki5v1watch4iss4x1y0dney4stems6z2tab1ipei4lk2obao4rget4tamotors6r2too4x0i3c0i2d0k2eam2c" +
        "h0nology8l1masek5nnis4va3f1g1h0d1eater2re6iaa2ckets5enda4ps2res2ol4j0maxx4x2k0maxx5l1m0all4n1o0day3kyo3ols3p1ray3shiba5tal3urs3wn2yota3s3r0a" +
        "de1ing4ining5vel0ers0insurance16ust3v2t1ube2i1nes3shu4v0s2w1z2ua1bank3s2g1k1nicom3versity8o2ol2ps2s1y1z2va0cations7na1guard7c1e0gas3ntures6r" +
        "isign5mögensberater2ung14sicherung10t2g1i0ajes4deo3g1king4llas4n1p1rgin4sa1ion4va1o3laanderen9n1odka3lvo3te1ing3o2yage5u2wales2mart4ter4ng0g" +
        "ou5tch0es6eather0channel12b0cam3er2site5d0ding5ibo2r3f1hoswho6ien2ki2lliamhill9n0dows4e1ners6me2oodside6rk0s2ld3w2s1tc1f3xbox3erox4ihuan4n2x" +
        "x2yz3yachts4hoo3maxun5ndex5e1odobashi7ga2kohama6u0tube6t1un3za0ppos4ra3ero3ip2m1one3uerich6w2"

    internal const val UTLDS = "ελ1υ2бг1ел3дети4ею2католик6ом3мкд2он1сква6онлайн5рг3рус2ф2сайт3рб3укр3қаз3հայ3ישראל5קום3ابوظبي5رامكو5لاردن4بحرين5جزائر5سعودية6عليان5مغرب5مار" +
        "ات5یران5بارت2زار4يتك3ھارت5تونس4سودان3رية5شبكة4عراق2ب2مان4فلسطين6قطر3كاثوليك6وم3مصر2ليسيا5وريتانيا7قع4همراه5پاکستان7ڀارت4कॉम3नेट3भारत0म्3ोत5स" +
        "ंगठन5বাংলা5ভারত2ৰত4ਭਾਰਤ4ભારત4ଭାରତ4இந்தியா6லங்கை6சிங்கப்பூர்11భారత్5ಭಾರತ4ഭാരതം5ලංකා4คอม3ไทย3ລາວ3გე2みんな3アマゾン4クラウド4グーグル4コム2ストア3セール3ファッション6ポイント4" +
        "世界2中信1国1國1文网3亚马逊3企业2佛山2信息2健康2八卦2公司1益2台湾1灣2商城1店1标2嘉里0大酒店5在线2大拿2天主教3娱乐2家電2广东2微博2慈善2我爱你3手机2招聘2政务1府2新加坡2闻2时尚2書籍2机构2淡马锡3游戏2澳門2点看2移动2组织机构4网址1店1站1络" +
        "2联通2谷歌2购物2通販2集团2電訊盈科4飞利浦3食品2餐厅2香格里拉3港2닷넷1컴2삼성2한국2"
}

/** What the scanner cuts text into. [symbol] is the one character a token always is. */
internal enum class LinkToken(val symbol: Char? = null) {
    WORD, UWORD, ASCIINUMERICAL, ALPHANUMERICAL, LOCALHOST, TLD, UTLD, SCHEME, SLASH_SCHEME, NUM, WS, NL, EMOJI, SYM,
    APOSTROPHE('\''), OPENBRACE('{'), CLOSEBRACE('}'), OPENBRACKET('['), CLOSEBRACKET(']'), OPENPAREN('('), CLOSEPAREN(')'),
    OPENANGLEBRACKET('<'), CLOSEANGLEBRACKET('>'), FULLWIDTHLEFTPAREN('\uFF08'), FULLWIDTHRIGHTPAREN('\uFF09'),
    LEFTCORNERBRACKET('\u300C'), RIGHTCORNERBRACKET('\u300D'), LEFTWHITECORNERBRACKET('\u300E'), RIGHTWHITECORNERBRACKET('\u300F'),
    FULLWIDTHLESSTHAN('\uFF1C'), FULLWIDTHGREATERTHAN('\uFF1E'), AMPERSAND('&'), ASTERISK('*'), AT('@'), BACKTICK('`'),
    CARET('^'), COLON(':'), COMMA(','), DOLLAR('$'), DOT('.'), EQUALS('='), EXCLAMATION('!'), HYPHEN('-'), PERCENT('%'),
    PIPE('|'), PLUS('+'), POUND('#'), QUERY('?'), QUOTE('"'), SLASH('/'), SEMI(';'), TILDE('~'), UNDERSCORE('_'),
    BACKSLASH('\\'), FULLWIDTHMIDDLEDOT('\u30FB'),
}
