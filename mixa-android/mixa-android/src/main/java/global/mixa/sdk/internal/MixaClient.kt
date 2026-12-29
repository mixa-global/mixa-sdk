package global.mixa.sdk.internal

import global.mixa.sdk.BuildConfig
import global.mixa.sdk.MixaAttribution
import global.mixa.sdk.MixaConfig
import global.mixa.sdk.MixaConsent
import global.mixa.sdk.MixaOrder
import global.mixa.sdk.MixaOrderResult
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.util.Locale
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService

internal class DeviceInfo(val type: String, val osVersion: String, val model: String, val appVersion: String?)

internal fun newId(prefix: String): String = "${prefix}_${newId()}"

/** Below normal priority, so the app's own work goes first. */
private fun backgroundThread(work: Runnable, name: String) = Thread(work, name).apply {
    isDaemon = true
    priority = Thread.NORM_PRIORITY - 1
}

private fun newId(): String = UUID.randomUUID().toString().replace("-", "")

/**
 * The SDK without Android dependencies. [state] is guarded by [lock]; disk and queue work happens on
 * [worker] and requests on [network], so callers never wait for either.
 */
internal class MixaClient(
    private val config: MixaConfig,
    private val device: DeviceInfo,
    dir: File,
    private val http: Http,
    private val log: (String) -> Unit,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    private val worker: ScheduledExecutorService =
        Executors.newSingleThreadScheduledExecutor { backgroundThread(it, "mixa-worker") }
    private val network =
        Executors.newSingleThreadExecutor { backgroundThread(it, "mixa-network") }

    private val baseUrl = config.eventsUrl.trimEnd('/')
    private val shopUrl = config.shopUrl?.trim()?.ifEmpty { null }
    private val attributionMs = config.attributionDays * 24L * 60 * 60 * 1000

    private val stateFile = File(dir, "state.json")
    private val lock = Any()
    private val state = State.parse(DeliveryQueue.readOrNull(stateFile))
    private var consent = state.consent ?: config.consent
    private var screenName: String? = null
    private var appOpenSent = false

    /** Link that opened the app; attached to the next event as its landing page. */
    private var pendingLink: Pair<String, String?>? = null

    private val events = DeliveryQueue(
        File(dir, "events"), maxItems = 500, maxBatch = 20, worker, network, clock, log,
    ) { bodies -> http.post("$baseUrl/v1/batch", bodies.joinToString(",", "{\"events\":[", "]}")) }

    /** Clicks and orders. Stored as `path`, a newline, then the JSON body. */
    private val requests = DeliveryQueue(
        File(dir, "requests"), maxItems = 100, maxBatch = 1, worker, network, clock, log,
    ) { (request) -> http.post(baseUrl + request.substringBefore('\n'), request.substringAfter('\n')) }

    init {
        val granted = consent == MixaConsent.GRANTED
        onWorker {
            events.load()
            requests.load()
            if (!granted) {
                events.clear()
                requests.clear()
            }
        }
        log("Started ${BuildConfig.SDK_VERSION}, consent $consent, sending to $baseUrl")
    }

    // Lifecycle

    fun onForeground() {
        val firstOpen = synchronized(lock) { !appOpenSent.also { appOpenSent = true } }
        if (firstOpen) track("app_open", emptyMap())
        onWorker {
            events.setForeground(true)
            requests.setForeground(true)
        }
    }

    fun onBackground() = onWorker {
        events.setForeground(false)
        requests.setForeground(false)
    }

    fun flush() = onWorker {
        events.send()
        requests.send()
    }

    // Attribution

    fun handleLink(url: String, referrer: String?): Boolean = synchronized(lock) {
        val shortUrl = url.clip(Links.MAX_LENGTH)
        if (!Links.isAppLink(shortUrl)) return false
        val params = Links.params(shortUrl)
        val link = Links.sanitize(shortUrl).clip(2048)
        val source = referrer?.let { Links.sanitize(it.clip(Links.MAX_LENGTH)).clip(2048) }
        pendingLink = link to source

        val now = clock()
        val utm = Links.utm(params)
        if (utm.isNotEmpty()) {
            state.utm = utm
            state.utmAt = now
        }

        val clickId = Links.clickId(params)
        // The last link wins. Opening the same link again does not extend its lifetime.
        if (clickId != null && clickId != activeClickId()) {
            val clickedAt = params.firstOrNull { it.first == "mixa_click_ts" }?.second?.toLongOrNull()
            state.clickId = clickId
            state.clickedAt = clickedAt?.takeIf { it in (now - attributionMs)..now } ?: now
            state.landingUrl = link
            state.landingReferrer = source
            log("Click captured: $clickId")
        }
        save()
        reportClick()
        clickId != null
    }

    fun clickId(): String? = synchronized(lock) { activeClickId() }

    fun attribution(): MixaAttribution = synchronized(lock) {
        val clickId = activeClickId()
        MixaAttribution(
            clickId = clickId,
            clickedAt = if (clickId == null) null else state.clickedAt,
            utm = activeUtm(),
            visitorId = state.visitorId,
            sessionId = activeSessionId(),
        )
    }

    fun clearClickId() = synchronized(lock) {
        removeClick()
        save()
    }

    fun decorateUrl(url: String): String = synchronized(lock) {
        val clickId = activeClickId() ?: return url
        Links.decorate(url, clickId, state.clickedAt)
    }

    private fun activeClickId(): String? {
        if (state.clickId != null && clock() - state.clickedAt > attributionMs) {
            removeClick()
            save()
        }
        return state.clickId
    }

    private fun removeClick() {
        state.clickId = null
        state.clickedAt = 0
        state.landingUrl = null
        state.landingReferrer = null
    }

    private fun activeUtm(): Map<String, String> {
        if (clock() - state.utmAt > attributionMs) state.utm = emptyMap()
        return state.utm
    }

    private fun activeSessionId(): String {
        val now = clock()
        val remaining = state.sessionExpiresAt - now
        if (remaining !in 1..SESSION_MS) state.sessionId = newId("s")
        // Extending at most once a minute avoids a disk write for every event.
        if (remaining !in (SESSION_MS - 60_000)..SESSION_MS) {
            state.sessionExpiresAt = now + SESSION_MS
            save()
        }
        return state.sessionId
    }

    /** Tells Mixa once per click that the shopper landed in the app. */
    private fun reportClick() {
        val clickId = activeClickId() ?: return
        if (consent != MixaConsent.GRANTED || state.reportedClickId == clickId) return
        val body = JSONObject()
            .put("clickId", clickId)
            .putOpt("landingUrl", state.landingUrl)
            .putOpt("referrer", state.landingReferrer)
            .put("timestamp", clock())
            .put("visitorId", state.visitorId)
            .put("sessionId", activeSessionId())
            .putCommon()
        state.reportedClickId = clickId
        save()
        onWorker { requests.add("/v1/click\n$body", immediate = true) }
    }

    // Events

    fun screen(name: String, properties: Map<String, Any?>) {
        synchronized(lock) { screenName = name.trim().clip(255).ifEmpty { null } }
        track("screen_view", properties)
    }

    fun track(name: String, properties: Map<String, Any?>, userId: String? = null): Unit = synchronized(lock) {
        if (consent != MixaConsent.GRANTED) return
        val clickId = activeClickId()
        if (config.affiliateOnly && clickId == null) return

        val type = name.lowercase(Locale.ROOT).takeIf { it in STANDARD_EVENTS }
        val customName = if (type == null) name.replace(UNSAFE_NAME_CHARS, "").trim().clip(120) else null
        if (customName?.isEmpty() == true) {
            log("Ignored an event without a name")
            return
        }

        val props = JSONObject()
        activeUtm().forEach { (key, value) -> props.put(key, value) }
        val values = JsonValues()
        properties.forEach { (key, value) -> props.putOpt(key, values.convert(value)) }

        val id = newId()
        val event = JSONObject()
            .put("eventType", type ?: "custom")
            .putOpt("eventName", customName)
            .put("eventId", id)
            .put("idempotencyKey", id)
            .put("schemaVersion", 1)
            .put("visitorId", state.visitorId)
            .put("sessionId", activeSessionId())
            .putOpt("clickId", clickId)
            .putOpt("userId", userId?.clip(128))
            .put("timestamp", clock())
            .putOpt("url", pendingLink?.first)
            .putOpt("referrer", pendingLink?.second)
            .putOpt("pageName", screenName)
            .putOpt("screenName", screenName)
            .putCommon()
            .put("properties", props)
            .put("metadata", metadata())
        pendingLink = null

        val body = event.toString()
        // The server silently discards larger events.
        if (body.toByteArray().size > MAX_EVENT_BYTES) {
            log("Dropped $name: larger than 32 KB")
            return
        }
        log("Queued ${customName ?: type}")
        onWorker { events.add(body) }
    }

    fun identify(userId: String, traits: Map<String, Any?>) {
        val safe = LinkedHashMap<String, Any?>()
        for ((key, value) in traits) {
            val text = value?.toString().orEmpty()
            when (key.lowercase(Locale.ROOT).filter(Char::isLetterOrDigit)) {
                in EMAIL_KEYS -> hash(text.trim().lowercase(Locale.ROOT))?.let { safe["email_sha256"] = it }
                in PHONE_KEYS -> {
                    val hashed = text.takeIf(SHA256::matches) ?: hash(text.filter { it in '0'..'9' })
                    hashed?.let { safe["phone_sha256"] = it }
                }
                else -> safe[key] = value
            }
        }
        track("identify", safe, userId.trim().ifEmpty { null })
    }

    private fun hash(value: String): String? = when {
        value.isEmpty() -> null
        SHA256.matches(value) -> value
        else -> MessageDigest.getInstance("SHA-256").digest(value.toByteArray())
            .joinToString("") { "%02x".format(Locale.ROOT, it) }
    }

    // Orders

    fun trackOrder(order: MixaOrder, onResult: (MixaOrderResult) -> Unit) {
        val rejected = synchronized(lock) { enqueueOrder(order, onResult) } ?: return
        log("Order not sent: ${rejected.message}")
        onResult(rejected)
    }

    /** Returns a result if the order was not queued; otherwise [onResult] is called later. */
    private fun enqueueOrder(order: MixaOrder, onResult: (MixaOrderResult) -> Unit): MixaOrderResult? {
        fun invalid(message: String) = MixaOrderResult(accepted = false, message = message)

        val number = order.orderNumber.trim()
        val currency = order.currency.trim().uppercase(Locale.ROOT)
        val coupon = order.couponCode?.trim()?.ifEmpty { null }?.clip(64)
        val clickId = activeClickId()
        when {
            consent != MixaConsent.GRANTED -> return invalid("Consent not granted")
            // Without a shop the server answers "ok" but never saves the order.
            shopUrl == null -> return invalid("Set shopUrl in MixaConfig to track orders")
            number.isEmpty() || number.length > 64 -> return invalid("orderNumber must have 1 to 64 characters")
            !order.orderValue.isFinite() || order.orderValue <= 0 -> return invalid("orderValue must be greater than 0")
            !CURRENCY.matches(currency) -> return invalid("currency must be a 3-letter ISO 4217 code")
            order.items.any { it.quantity < 1 || !it.price.isFinite() || it.price < 0 } ->
                return invalid("Each item needs quantity >= 1 and price >= 0")
            clickId == null && coupon == null -> return invalid("No Mixa click or coupon on this order")
        }

        val key = "order_${shopUrl}_$number".clip(128)
        if (state.orders.any { it.key == key }) {
            return MixaOrderResult(accepted = true, deduplicated = true, message = "Already tracked")
        }

        val utm = activeUtm()
        val metadata = metadata()
            .put("repeatOrder", clickId != null && state.orders.any { it.clickId == clickId })
            .put("eventId", key)
        val body = JSONObject()
            .put("orderNumber", number)
            .put("orderValue", order.orderValue)
            .put("currency", currency)
            .putOpt("clickId", clickId)
            .putOpt("couponCode", coupon)
            .putOpt("utmSource", utm["utm_source"]?.clip(64))
            .putOpt("utmMedium", utm["utm_medium"]?.clip(64))
            .putOpt("utmCampaign", utm["utm_campaign"]?.clip(128))
            .put("visitorId", state.visitorId)
            .put("sessionId", activeSessionId())
            .put("timestamp", clock())
            .put("idempotencyKey", key)
            .putCommon()
            .put("metadata", metadata)
        if (order.items.isNotEmpty()) body.put("lineItems", lineItems(order))

        state.orders = (state.orders + State.SentOrder(key, clickId)).takeLast(50)
        save()
        log("Order $number queued")

        onWorker {
            requests.add("/v1/order\n$body", immediate = true) { delivery ->
                if (delivery == Delivery.REJECTED) forgetOrder(key)
                onResult(
                    when (delivery) {
                        Delivery.DELIVERED -> MixaOrderResult(accepted = true)
                        Delivery.QUEUED -> MixaOrderResult(accepted = false, queued = true, message = "Will retry")
                        Delivery.REJECTED -> invalid("Mixa rejected the order")
                    },
                )
            }
        }
        return null
    }

    private fun forgetOrder(key: String) = synchronized(lock) {
        state.orders = state.orders.filter { it.key != key }
        save()
    }

    private fun lineItems(order: MixaOrder) = JSONArray().also { array ->
        order.items.take(100).forEach {
            array.put(
                JSONObject()
                    .put("title", it.title.clip(255))
                    .put("quantity", it.quantity)
                    .put("price", it.price)
                    .putOpt("productId", it.productId?.clip(128))
                    .putOpt("sku", it.sku?.clip(128))
                    .putOpt("variantId", it.variantId?.clip(128))
                    .putOpt("vendor", it.vendor?.clip(128)),
            )
        }
    }

    // Consent

    fun consent(): MixaConsent = synchronized(lock) { consent }

    fun setConsent(value: MixaConsent): Unit = synchronized(lock) {
        consent = value
        state.consent = value
        save()
        log("Consent $value")
        if (value == MixaConsent.GRANTED) {
            // A click captured while consent was pending is only in memory until now.
            reportClick()
        } else {
            onWorker {
                events.clear()
                requests.clear()
            }
        }
    }

    fun forget(): Unit = synchronized(lock) {
        val fresh = State()
        state.visitorId = fresh.visitorId
        state.sessionId = fresh.sessionId
        state.sessionExpiresAt = 0
        state.reportedClickId = null
        state.utm = emptyMap()
        state.orders = emptyList()
        removeClick()
        pendingLink = null
        setConsent(MixaConsent.DENIED)
    }

    // Helpers

    private fun save() {
        val text = if (consent == MixaConsent.GRANTED) state.toJson() else state.consentOnlyJson()
        onWorker { DeliveryQueue.writeAtomically(stateFile, text) }
    }

    private fun onWorker(block: () -> Unit) {
        worker.execute {
            try {
                block()
            } catch (e: Exception) {
                log("Unexpected error: $e")
            }
        }
    }

    private fun JSONObject.putCommon(): JSONObject = this
        .put("brandId", config.brandId)
        .putOpt("shopId", config.shopId?.clip(128))
        .putOpt("shopUrl", shopUrl?.clip(255))
        .put("platform", "android")
        .putOpt("appVersion", device.appVersion?.clip(32))
        .put("sdkVersion", BuildConfig.SDK_VERSION)

    private fun metadata(): JSONObject {
        val json = JSONObject().put(
            "device",
            JSONObject()
                .put("type", device.type)
                .put("os", "Android")
                .put("osVersion", device.osVersion)
                .put("model", device.model),
        )
        if (config.testMode) json.put("test", true)
        return json
    }

    private companion object {
        const val SESSION_MS = 30 * 60 * 1000L
        const val MAX_EVENT_BYTES = 32 * 1024
        val CURRENCY = Regex("^[A-Z]{3}$")
        val SHA256 = Regex("^[a-f0-9]{64}$")

        /** The server drops events whose name contains any of these. */
        val UNSAFE_NAME_CHARS = Regex("[\\u0000-\\u001f\\u007f<>\"'`\\\\]")
        val EMAIL_KEYS = setOf("email", "emailaddress")
        val PHONE_KEYS = setOf("phone", "phonenumber", "mobile", "mobilenumber")
        val STANDARD_EVENTS = setOf(
            "page_view", "screen_view", "app_open", "product_view", "collection_view", "add_to_cart",
            "remove_from_cart", "checkout_started", "begin_checkout", "checkout_completed", "coupon_applied",
            "purchase", "refund", "button_click", "search", "click", "affiliate_click", "creator_link_click",
            "identify", "custom",
        )
    }
}

/**
 * Turns event properties into JSON. Values JSON cannot represent, such as NaN, are left out rather than
 * failing the event, and so is anything nested without end.
 */
private class JsonValues {
    private var remaining = 10_000

    fun convert(value: Any?, depth: Int = 0): Any? {
        if (value == null || depth > MAX_DEPTH || remaining-- <= 0) return null
        return when (value) {
            is String, is Boolean, is Int, is Long -> value
            is Number -> value.toDouble().takeIf { it.isFinite() }
            is Map<*, *> -> JSONObject().also { json ->
                value.forEach { (key, item) -> json.putOpt(key.toString(), convert(item, depth + 1)) }
            }
            is Iterable<*> -> JSONArray().also { array ->
                value.forEach { item -> convert(item, depth + 1)?.let(array::put) }
            }
            is Array<*> -> convert(value.asList(), depth)
            else -> value.toString()
        }
    }

    private companion object {
        const val MAX_DEPTH = 10
    }
}
