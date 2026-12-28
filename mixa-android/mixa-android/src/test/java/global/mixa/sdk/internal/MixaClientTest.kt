package global.mixa.sdk.internal

import global.mixa.sdk.MixaConfig
import global.mixa.sdk.MixaConsent
import global.mixa.sdk.MixaOrder
import global.mixa.sdk.MixaOrderResult
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

class MixaClientTest {
    @get:Rule
    val folder = TemporaryFolder()

    private class FakeServer : Http {
        val requests = CopyOnWriteArrayList<Pair<String, JSONObject>>()

        @Volatile
        var respond: (path: String, body: JSONObject) -> Int = { _, _ -> 202 }

        override fun post(url: String, body: String): HttpResult {
            val path = url.removePrefix("https://test.mixa")
            val json = JSONObject(body)
            requests += path to json
            return HttpResult(respond(path, json))
        }

        fun bodies(path: String) = requests.filter { it.first == path }.map { it.second }

        fun events() = bodies("/v1/batch").flatMap { batch ->
            val events = batch.getJSONArray("events")
            (0 until events.length()).map { events.getJSONObject(it) }
        }

        fun event(type: String) = events().first { it.getString("eventType") == type }
    }

    private val server = FakeServer()
    private val day = 24 * 60 * 60 * 1000L

    @Volatile
    private var now = 1_800_000_000_000L

    private val link = "https://shop.com/product/1?utm_source=mixa&mixa_clickId=mxFirst12345"

    private fun client(
        shopUrl: String? = "shop.com",
        consent: MixaConsent = MixaConsent.GRANTED,
        affiliateOnly: Boolean = false,
    ) = MixaClient(
        config = MixaConfig(
            brandId = "0123456789abcdef01234567",
            shopUrl = shopUrl,
            eventsUrl = "https://test.mixa",
            consent = consent,
            affiliateOnly = affiliateOnly,
        ),
        device = DeviceInfo("mobile", "15", "Pixel", "1.4.2"),
        dir = folder.root,
        http = server,
        log = {},
        clock = { now },
    )

    private fun waitUntil(what: String, condition: () -> Boolean) {
        val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
        while (!condition()) {
            if (System.nanoTime() > end) throw AssertionError("Timed out waiting for: $what")
            Thread.sleep(5)
        }
    }

    /** Lets queued background work finish when the test expects nothing to happen. */
    private fun settle() = Thread.sleep(200)

    /** Waits for the state file, which the next launch reads. */
    private fun waitForState(text: String) = waitUntil("saved state with $text") {
        // Unlike Android, Android Studio's Java removes the old file before a rename, so it can be missing.
        DeliveryQueue.readOrNull(folder.root.resolve("state.json"))?.contains(text) == true
    }

    private fun MixaClient.order(number: String, coupon: String? = null): MixaOrderResult {
        val results = LinkedBlockingQueue<MixaOrderResult>()
        trackOrder(MixaOrder(number, 120.5, "aed", coupon)) { results += it }
        return results.poll(5, TimeUnit.SECONDS) ?: throw AssertionError("No order result")
    }

    @Test
    fun linkIsReportedOnceAndAttachedToEvents() {
        val client = client()
        assertTrue(client.handleLink(link, "android-app://com.android.chrome"))
        client.handleLink(link, null)
        client.onForeground()
        client.screen("Home", mapOf("price" to 9.5, "bad" to Double.NaN))
        client.flush()
        waitUntil("both events") { server.events().size == 2 }

        val click = server.bodies("/v1/click").single()
        assertEquals("mxFirst12345", click.getString("clickId"))
        assertEquals("android", click.getString("platform"))
        assertEquals("android-app://com.android.chrome", click.getString("referrer"))

        val open = server.event("app_open")
        assertEquals("mxFirst12345", open.getString("clickId"))
        assertTrue(open.getString("url").startsWith("https://shop.com/product/1"))
        assertEquals("mixa", open.getJSONObject("properties").getString("utm_source"))

        val screen = server.event("screen_view")
        assertFalse(screen.has("url"))
        assertEquals("Home", screen.getString("pageName"))
        assertEquals("1.4.2", screen.getString("appVersion"))
        assertEquals(9.5, screen.getJSONObject("properties").getDouble("price"), 0.0)
        assertFalse(screen.getJSONObject("properties").has("bad"))
    }

    @Test
    fun lastLinkWinsAndExpiresAfterThirtyDays() {
        val client = client()
        client.handleLink(link, null)
        client.handleLink("store://shop?mixa_clickId=mxSecond1234", null)
        client.handleLink("store://shop", null)
        assertEquals("mxSecond1234", client.clickId())

        now += 29 * day
        client.handleLink("store://shop?mixa_clickId=mxSecond1234", null)
        now += 2 * day
        assertNull(client.clickId())
    }

    @Test
    fun identitySurvivesRestartAndSessionExpires() {
        val first = client()
        first.handleLink(link, null)
        val before = first.attribution()
        waitForState(before.sessionId)

        val after = client().attribution()
        assertEquals(before.visitorId, after.visitorId)
        assertEquals(before.sessionId, after.sessionId)
        assertEquals("mxFirst12345", after.clickId)

        now += 31 * 60 * 1000
        val later = client().attribution()
        assertEquals(before.visitorId, later.visitorId)
        assertNotEquals(before.sessionId, later.sessionId)
    }

    @Test
    fun offlineEventsAreSentByTheNextLaunch() {
        server.respond = { _, _ -> throw java.io.IOException("offline") }
        val offline = client()
        offline.track("add_to_cart", emptyMap())
        offline.flush()
        waitUntil("an attempt") { server.requests.isNotEmpty() }
        settle()

        server.requests.clear()
        server.respond = { _, _ -> 202 }
        client().onForeground()
        waitUntil("the stored event") { server.events().any { it.getString("eventType") == "add_to_cart" } }
    }

    @Test
    fun oneRejectedEventDoesNotLoseTheOthers() {
        server.respond = { _, body -> if (body.toString().contains("poison")) 400 else 202 }
        val client = client()
        listOf("one", "poison", "two").forEach { client.track(it, emptyMap()) }
        client.flush()
        waitUntil("the good events alone") {
            server.bodies("/v1/batch").filter { it.getJSONArray("events").length() == 1 }.size == 3
        }
        client.flush()
        settle()
        assertEquals(4, server.requests.size)
    }

    @Test
    fun largeQueuesAreSplitIntoBatches() {
        val client = client()
        repeat(45) { client.track("search", emptyMap()) }
        client.flush()
        waitUntil("all events") { server.events().size == 45 }
        assertTrue(server.bodies("/v1/batch").all { it.getJSONArray("events").length() <= 20 })
        assertEquals(45, server.events().map { it.getString("eventId") }.toSet().size)
    }

    @Test
    fun customNamesAreMadeSafeAndOversizedEventsDropped() {
        val client = client()
        client.track("Today's <deal>", emptyMap())
        client.track("huge", mapOf("text" to "x".repeat(40_000)))
        client.flush()
        waitUntil("the event") { server.events().isNotEmpty() }
        val event = server.events().single()
        assertEquals("custom", event.getString("eventType"))
        assertEquals("Todays deal", event.getString("eventName"))
    }

    @Test
    fun identifyHashesContactDetails() {
        val client = client()
        client.identify("customer_1", mapOf("email" to " Jo@X.com ", "phone" to "+971 50-123", "plan" to "gold"))
        client.flush()
        waitUntil("identify") { server.events().isNotEmpty() }
        val event = server.events().single()
        val traits = event.getJSONObject("properties")
        assertEquals("customer_1", event.getString("userId"))
        assertEquals("7979608ae9748b0c8b47edaa1344f6e175cb02a4cecb8d6f2a7ed5e23e65abe9", traits.getString("email_sha256"))
        assertEquals("gold", traits.getString("plan"))
        assertFalse(event.toString().contains("jo@x.com", ignoreCase = true))
        assertFalse(event.toString().contains("97150123"))
    }

    @Test
    fun orderIsSentOnce() {
        val client = client()
        client.handleLink(link, null)
        assertTrue(client.order("A-1").accepted)
        assertTrue(client.order("A-1").deduplicated)
        assertTrue(client.order("A-2").accepted)

        val orders = server.bodies("/v1/order")
        assertEquals(listOf("A-1", "A-2"), orders.map { it.getString("orderNumber") })
        assertEquals("AED", orders[0].getString("currency"))
        assertEquals("shop.com", orders[0].getString("shopUrl"))
        assertEquals("order_shop.com_A-1", orders[0].getString("idempotencyKey"))
        assertFalse(orders[0].getJSONObject("metadata").getBoolean("repeatOrder"))
        assertTrue(orders[1].getJSONObject("metadata").getBoolean("repeatOrder"))
    }

    @Test
    fun failedOrderIsRetriedByTheNextLaunch() {
        server.respond = { path, _ -> if (path == "/v1/order") 503 else 202 }
        val first = client()
        first.handleLink(link, null)
        assertTrue(first.order("A-1").queued)

        settle()
        server.requests.clear()
        server.respond = { _, _ -> 200 }
        client().onForeground()
        waitUntil("the order") { server.bodies("/v1/order").size == 1 }
    }

    @Test
    fun rejectedOrderCanBeTrackedAgain() {
        val client = client()
        server.respond = { _, _ -> 400 }
        assertFalse(client.order("A-1", coupon = "X0001").accepted)
        server.respond = { _, _ -> 200 }
        assertTrue(client.order("A-1", coupon = "X0001").accepted)
    }

    @Test
    fun invalidOrdersAreRefused() {
        assertEquals("No Mixa click or coupon on this order", client().order("A-1").message)
        assertTrue(client(shopUrl = null).order("A-1", coupon = "X0001").message!!.contains("shopUrl"))
        assertTrue(server.requests.isEmpty())
    }

    @Test
    fun nothingIsSentOrStoredBeforeConsent() {
        val client = client(consent = MixaConsent.PENDING)
        client.handleLink(link, null)
        client.onForeground()
        client.track("search", emptyMap())
        client.flush()
        settle()
        assertTrue(server.requests.isEmpty())
        assertFalse(folder.root.walk().filter { it.isFile }.any { it.readText().contains("mxFirst") })

        client.setConsent(MixaConsent.GRANTED)
        waitUntil("the click") { server.bodies("/v1/click").size == 1 }
        waitForState("mxFirst12345")
        assertEquals("mxFirst12345", client(consent = MixaConsent.PENDING).clickId())
    }

    @Test
    fun denialAndForgetAreRemembered() {
        val client = client()
        client.handleLink(link, null)
        val visitor = client.attribution().visitorId
        waitUntil("the click") { server.requests.size == 1 }
        server.requests.clear()
        client.forget()
        client.track("search", emptyMap())
        client.flush()
        waitForState("DENIED")
        settle()

        val next = client()
        assertEquals(MixaConsent.DENIED, next.consent())
        assertNull(next.clickId())
        assertNotEquals(visitor, next.attribution().visitorId)
        assertTrue(server.requests.isEmpty())
    }

    @Test
    fun affiliateOnlyNeedsAClick() {
        val client = client(affiliateOnly = true)
        client.track("search", emptyMap())
        client.handleLink(link, null)
        client.track("add_to_cart", emptyMap())
        client.flush()
        waitUntil("the event") { server.events().isNotEmpty() }
        assertEquals("add_to_cart", server.events().single().getString("eventType"))
    }
}
