package com.yidhan.core.session

import java.net.URI
import java.net.URISyntaxException
import java.net.URLDecoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64

/** The sign-in providers besides email, in the web's order (`src/components/Auth.tsx`). */
enum class OAuthProvider(val id: String, val label: String) {
    GOOGLE("google", "Google"),
    GITHUB("github", "GitHub"),
}

/** The words around the provider buttons, from `src/components/Auth.tsx`. */
object OAuthCopy {
    const val REDIRECTING = "Redirecting..."
    const val DIVIDER = "or continue with email"

    /** For TalkBack: the button shows only the name next to the mark. */
    fun describe(provider: OAuthProvider) = "Sign in with ${provider.label}"
}

/**
 * The address the auth server sends the browser back to. The owner adds it to Supabase's
 * Redirect URLs by hand (`docs/setup/github-oauth-setup.md`), and the app's manifest registers
 * it. The iPhone uses the same one.
 *
 * Any app or web page can open this address, so what arrives here proves nothing by itself:
 * [AppSession.handleSignInCallback] decides whether it was asked for.
 */
object OAuthCallback {
    const val SCHEME = "com.yidhan.app"
    const val HOST = "auth-callback"
    const val URL = "$SCHEME://$HOST"

    sealed interface Parsed {
        /** One authorization code. */
        class Code(val value: String) : Parsed

        /** An error from the provider or the auth server, or no usable code. */
        data object Failed : Parsed

        /** Another scheme or host, a path, a port or a user. */
        data object NotTheCallback : Parsed
    }

    private val ERROR_NAMES = setOf("error", "error_code", "error_description")

    /** Supabase's codes are UUIDs. Nothing odd is ever sent to the token endpoint. */
    private val PLAUSIBLE_CODE = Regex("[A-Za-z0-9._~-]{8,512}")

    /** Exact match only. The code comes from the query, once; an error anywhere wins over it. */
    fun parse(url: String): Parsed {
        val uri = try {
            URI(url)
        } catch (_: URISyntaxException) {
            return Parsed.NotTheCallback
        }
        val isCallback = uri.scheme.equals(SCHEME, ignoreCase = true) &&
            // The whole authority, so a user or a port does not pass.
            uri.rawAuthority.equals(HOST, ignoreCase = true) &&
            (uri.rawPath.isNullOrEmpty() || uri.rawPath == "/")
        if (!isCallback) return Parsed.NotTheCallback

        val query = fields(uri.rawQuery)
        if ((query + fields(uri.rawFragment)).any { (name, _) -> name in ERROR_NAMES }) return Parsed.Failed
        val code = query.filter { (name, _) -> name == "code" }.singleOrNull()?.second
        return if (code != null && PLAUSIBLE_CODE.matches(code)) Parsed.Code(code) else Parsed.Failed
    }

    private fun fields(raw: String?): List<Pair<String, String>> = raw.orEmpty().split('&').map {
        decode(it.substringBefore('=')) to decode(it.substringAfter('=', ""))
    }

    // URI has already refused a broken percent escape.
    private fun decode(text: String) = URLDecoder.decode(text, "UTF-8")
}

/**
 * One browser sign-in the reader started. [verifier] is the PKCE secret: the auth server gives
 * a session for a code only together with the verifier of the sign-in that code belongs to. So
 * a code from someone else's sign-in, or a code another app read from the callback, is no use.
 */
class OAuthRequest(val provider: OAuthProvider, val verifier: String) {
    /** What the authorize address carries: the verifier's SHA-256 (`S256`). */
    val challenge: String get() = encode(MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray(Charsets.US_ASCII)))

    override fun toString() = "OAuthRequest"

    companion object {
        fun new(provider: OAuthProvider) = OAuthRequest(provider, encode(ByteArray(64).also(SecureRandom()::nextBytes)))

        private fun encode(bytes: ByteArray) = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
    }
}

/**
 * Holds the one browser sign-in the app is waiting for. The app keeps it on disk: Android can
 * end the app's process while the browser is in front, and the callback then starts a new one.
 *
 * Called on the main thread. A change must be visible to the next [load] at once.
 */
interface OAuthRequestStore {
    fun load(): OAuthRequest?
    fun save(request: OAuthRequest)
    fun clear()
}

/** Keeps the request for as long as the process lives. */
class MemoryOAuthRequestStore(private var request: OAuthRequest? = null) : OAuthRequestStore {
    override fun load() = request
    override fun save(request: OAuthRequest) {
        this.request = request
    }
    override fun clear() {
        request = null
    }
}
