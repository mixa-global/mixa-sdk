package global.mixa.sdk.internal

import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder

/** Reads Mixa parameters from links and removes personal data from URLs before they are sent. */
internal object Links {
    private val CLICK_KEYS =
        listOf("mixa_clickId", "utm_mixa_clickId", "utm_clickId", "utm_clickid", "clickId", "clickid")
    private val CLICK_ID = Regex("^(mx[A-Za-z0-9_-]{8,64}|[a-fA-F0-9]{24})$")

    /** Links longer than this are cut before they are read. Any app can open one, on the main thread. */
    const val MAX_LENGTH = 8192
    private const val MAX_UTM = 20
    private val STANDARD_UTM = setOf("utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content", "utm_id")

    /** The lengths are limited because open-ended ones take minutes on a long text without an address. */
    private val EMAIL =
        Regex("[A-Z0-9._%+-]{1,64}@[A-Z0-9.-]{1,255}\\.[A-Z]{2,24}", RegexOption.IGNORE_CASE)
    private val PHONE = Regex("\\+\\d[\\d\\s().-]{7,}\\d")
    private val PATH_TOKEN = Regex("^[A-Za-z0-9_-]{32,}$")
    private val SAFE_KEY = Regex("^(utm_|mixa_)", RegexOption.IGNORE_CASE)
    private val SENSITIVE_KEY = Regex(
        "^(e-?mail|email_?address|customer_?email|phone|phone_?number|tel|telephone|mobile|msisdn|" +
            "whatsapp|token|access_?token|id_?token|refresh_?token|auth|authorization|password|passwd|" +
            "pwd|pass|secret|api_?key|key|session_?id|sig|signature|otp|code|reset_?token|ssn|card|" +
            "card_?number|cc|cvv|first_?name|last_?name|full_?name|name|address|address1|address2|" +
            "street|zip|postcode|postal_?code|dob|birthday|checkout_?token|cart_?token|" +
            "state|nonce|oauth_?token|oauth_?verifier|code_?verifier|ticket|assertion|credential|" +
            "client_?secret|jwt|saml_?request|saml_?response|relay_?state|session|session_?token|" +
            "magic_?link|user|user_?name|login|pin)$",
        RegexOption.IGNORE_CASE,
    )

    /** Found anywhere in a key, such as `payment_intent_client_secret` or `X-Amz-Signature`. */
    private val SENSITIVE_WORD = Regex(
        "token|secret|passw|passcode|credential|signature|verifier|e-?mail|api[_-]?key|auth[_-]?code|phone[_-]?number",
        RegexOption.IGNORE_CASE,
    )
    private val JWT = Regex("^eyJ[A-Za-z0-9_-]+\\.")

    /** Apps also open files, phone numbers and mail addresses. Those are private and never carry a click. */
    private val APP_LINK =
        Regex("^(?!(file|content|android\\.resource)://)[a-z][a-z0-9+.-]*://", RegexOption.IGNORE_CASE)

    fun isAppLink(url: String): Boolean = APP_LINK.containsMatchIn(url)

    /** `scheme://host/path`, `query` and `fragment`, each without its separator. */
    private class Parts(val base: String, val query: String?, val fragment: String?)

    private fun split(url: String): Parts {
        val beforeFragment = url.substringBefore('#')
        return Parts(
            base = beforeFragment.substringBefore('?'),
            query = beforeFragment.substringAfter('?', "").ifEmpty { null },
            fragment = url.substringAfter('#', "").ifEmpty { null },
        )
    }

    private fun Parts.join(): String =
        base + (query?.let { "?$it" } ?: "") + (fragment?.let { "#$it" } ?: "")

    private fun parseQuery(query: String?): List<Pair<String, String>> =
        query.orEmpty().split('&').filter { it.isNotEmpty() }
            .map { decode(it.substringBefore('=')) to decode(it.substringAfter('=', "")) }

    private fun buildQuery(params: List<Pair<String, String>>): String? =
        params.joinToString("&") { "${encode(it.first)}=${encode(it.second)}" }.ifEmpty { null }

    private fun decode(value: String): String = try {
        URLDecoder.decode(value, "UTF-8")
    } catch (_: IllegalArgumentException) {
        value
    }

    private fun encode(value: String): String = URLEncoder.encode(value, "UTF-8")

    fun params(url: String): List<Pair<String, String>> = parseQuery(split(url).query)

    /** Any app can open a link, so only IDs in Mixa's own format are accepted. */
    fun clickId(params: List<Pair<String, String>>): String? =
        CLICK_KEYS.firstNotNullOfOrNull { key ->
            params.firstOrNull { it.first == key && CLICK_ID.matches(it.second) }?.second
        }

    /** Limited in number, since they are added to every event and the server drops large events. */
    fun utm(params: List<Pair<String, String>>): Map<String, String> =
        params.filter { (key, value) -> key.startsWith("utm_") && key !in CLICK_KEYS && value.isNotEmpty() }
            .sortedBy { it.first !in STANDARD_UTM }
            .take(MAX_UTM)
            .associate { (key, value) -> key.clip(64) to redact(key, value).clip(256) }

    fun sanitize(url: String): String {
        val parts = split(url)
        return Parts(
            base = sanitizeBase(parts.base),
            query = sanitizeQuery(parts.query),
            fragment = parts.fragment?.let {
                if ('=' in it) sanitizeQuery(it) else EMAIL.replace(decode(it), "[email]")
            },
        ).join()
    }

    private fun sanitizeBase(base: String): String {
        val scheme = base.substringBefore("://", "")
        val rest = if (scheme.isEmpty()) base else base.substringAfter("://")
        val segments = rest.split('/')
        // The first segment is the host; drop "user:password@" from it.
        val clean = listOf(segments.first().substringAfterLast('@')) + segments.drop(1).map(::sanitizeSegment)
        return (if (scheme.isEmpty()) "" else "$scheme://") + clean.joinToString("/")
    }

    private fun sanitizeSegment(segment: String): String = when {
        EMAIL.containsMatchIn(decode(segment)) -> "[email]"
        JWT.containsMatchIn(segment) -> ":token"
        PATH_TOKEN.matches(segment) && segment.any(Char::isDigit) && segment.count { it == '-' } < 3 -> ":token"
        else -> segment
    }

    private fun sanitizeQuery(query: String?): String? =
        buildQuery(parseQuery(query).map { (key, value) -> key to redact(key, value) })

    private fun redact(key: String, value: String): String {
        val sensitive = SENSITIVE_KEY.matches(key) || SENSITIVE_WORD.containsMatchIn(key)
        if (sensitive && !SAFE_KEY.containsMatchIn(key)) return "[redacted]"
        return PHONE.replace(EMAIL.replace(value, "[email]")) {
            if (it.value.count(Char::isDigit) >= 9) "[phone]" else it.value
        }
    }

    fun decorate(url: String, clickId: String, clickedAt: Long): String {
        if (!url.startsWith("https://", true) && !url.startsWith("http://", true)) return url
        val parts = split(url)
        val kept = parts.query.orEmpty().split('&').filter {
            it.isNotEmpty() && it.substringBefore('=') !in listOf("mixa_clickId", "mixa_click_ts")
        }
        val query = (kept + "mixa_clickId=$clickId" + "mixa_click_ts=$clickedAt").joinToString("&")
        return Parts(parts.base, query, parts.fragment).join()
    }

    /** https, or plain http to the development machine (10.0.2.2 is the host as seen by the emulator). */
    fun isAllowedEventsUrl(url: String): Boolean {
        val uri = try {
            URI(url)
        } catch (_: Exception) {
            return false
        }
        if (uri.host.isNullOrEmpty() || uri.query != null || uri.fragment != null || uri.userInfo != null) return false
        return uri.scheme == "https" ||
            (uri.scheme == "http" && uri.host in listOf("localhost", "127.0.0.1", "10.0.2.2"))
    }
}

/** Cuts to [max] UTF-16 units, the unit the server counts, without splitting a surrogate pair. */
internal fun String.clip(max: Int): String = when {
    length <= max -> this
    this[max - 1].isHighSurrogate() -> substring(0, max - 1)
    else -> substring(0, max)
}
