package global.mixa.sdk.internal

import global.mixa.sdk.MixaConfig
import global.mixa.sdk.MixaConsent
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.util.concurrent.CopyOnWriteArrayList

/**
 * Any app or website can open a link in the host app, and the app can pass any property. Neither may
 * freeze it, crash it or stop its tracking.
 */
class HostileInputTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val events = CopyOnWriteArrayList<JSONObject>()
    private var http = Http { _, body ->
        JSONObject(body).optJSONArray("events")?.let { all ->
            (0 until all.length()).forEach { events += all.getJSONObject(it) }
        }
        HttpResult(202)
    }

    private fun client(consent: MixaConsent = MixaConsent.GRANTED) = MixaClient(
        config = MixaConfig(brandId = "0123456789abcdef01234567", eventsUrl = "https://test.mixa", consent = consent),
        device = DeviceInfo("mobile", "15", "Pixel", "1.0"),
        dir = folder.root,
        http = http,
        log = {},
    )

    private fun milliseconds(work: () -> Unit): Double {
        val start = System.nanoTime()
        work()
        return (System.nanoTime() - start) / 1e6
    }

    private fun sentEvents(client: MixaClient, count: Int): List<JSONObject> {
        client.flush()
        repeat(400) { if (events.size < count) Thread.sleep(5) }
        assertEquals(count, events.size)
        return events
    }

    @Test
    fun longLinksDoNotBlockTheApp() {
        val client = client()
        val units = listOf("a", "a.", "a@", "a@a.", "+123456789012 ", "+1(", "%2B1234567890%20", "/a", "&utm_a=1")
        val slow = units.map { unit ->
            val link = "store://product/1?q=" + unit.repeat(200_000 / unit.length)
            unit to milliseconds { client.handleLink(link, link) }
        }.onEach { println("link of ${it.first}: ${it.second} ms") }.filter { it.second > 1000 } // generous, for busy computers
        assertTrue("Too slow: $slow", slow.isEmpty())
    }

    @Test
    fun manyUtmParametersDoNotStopTracking() {
        val client = client()
        val utm = (0 until 300).joinToString("&") { "utm_x$it=" + "v".repeat(10) } + "&utm_source=mixa"
        client.handleLink("store://home?mixa_clickId=mxFirst12345&$utm", null)
        client.track("after", emptyMap())
        val event = sentEvents(client, 1).last()
        assertEquals("mxFirst12345", event.getString("clickId"))
        assertEquals("mixa", event.getJSONObject("properties").getString("utm_source"))
        assertEquals(20, event.getJSONObject("properties").length())
    }

    @Test
    fun endlesslyNestedPropertiesDoNotCrash() {
        val loop = HashMap<String, Any?>()
        loop["self"] = loop
        val client = client()
        client.track("loop", mapOf("loop" to loop, "price" to 5))
        assertEquals(5, sentEvents(client, 1)[0].getJSONObject("properties").getInt("price"))
    }

    @Test
    fun signInLinksDoNotLeakCredentials() {
        val link = Links.sanitize(
            "store://oauth?state=S3CRET&nonce=S3CRET&oauth_token=S3CRET&oauth_verifier=S3CRET&ticket=S3CRET" +
                "&client_secret=S3CRET&jwt=S3CRET&SAMLResponse=S3CRET&magic_link=S3CRET&username=S3CRET&pin=S3CRET",
        )
        assertFalse(link, "S3CRET" in link)
    }

    /** Payment and sign-in providers return to the app with links like these. */
    @Test
    fun providerLinksDoNotLeakCredentials() {
        val jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJTM0NSRVQifQ.S3CRET-a-b-c_d"
        for (link in listOf(
            "store://pay?payment_intent_client_secret=S3CRET&setup_intent_client_secret=S3CRET",
            "store://login?invite_token=S3CRET&access-token=S3CRET&auth_code=S3CRET&authCode=S3CRET",
            "https://s.com/f?X-Amz-Signature=S3CRET&new_password=S3CRET&x-api-key=S3CRET",
            "https://s.com/verify/$jwt",
        )) {
            val clean = Links.sanitize(link)
            assertFalse(clean, "S3CRET" in clean)
        }
        val shop = "https://s.com/books/a-very-long-product-name-for-2026?author=Ann&size=M&color=red&page=2"
        assertEquals(shop, Links.sanitize(shop))
    }

    /** Android apps also open files, phone numbers and mail addresses with a VIEW intent. */
    @Test
    fun onlyAppAndWebLinksAreRecorded() {
        val client = client()
        for (link in listOf(
            "tel:+971501234567", "mailto:jo@x.com?subject=S3CRET", "content://media/S3CRET.pdf",
            "file:///storage/Passport-S3CRET.pdf", "FILE:///S3CRET", "geo:25.2,55.3", "data:text/plain,S3CRET",
        )) {
            assertFalse(link, client.handleLink(link, null))
        }
        client.track("after", emptyMap())
        assertFalse(sentEvents(client, 1)[0].has("url"))
    }

    @Test
    fun emailAndPhoneTraitsAreHashedHoweverTheyAreSpelled() {
        val client = client()
        client.identify("c1", mapOf("Email" to "jo@x.com", "Phone-Number" to "+971 50 123 4567", "plan" to "gold"))
        val properties = sentEvents(client, 1)[0].getJSONObject("properties")
        assertEquals(setOf("email_sha256", "phone_sha256", "plan"), properties.keys().asSequence().toSet())
    }

    /** A later version may add or drop fields; an update must not lose the click or the consent. */
    @Test
    fun stateFromAnotherVersionIsKept() {
        folder.root.resolve("state.json").writeText(
            """{"consent":"GRANTED","visitorId":"v_old","clickId":"mxOld1234567",
                "clickedAt":${System.currentTimeMillis() - 1000},"fromTheFuture":{"a":1}}""",
        )
        val client = client(MixaConsent.PENDING)
        assertEquals(MixaConsent.GRANTED, client.consent())
        assertEquals("mxOld1234567", client.clickId())
        assertEquals("v_old", client.attribution().visitorId)
    }

    /** An Error on the network thread would end the host app's process. */
    @Test
    fun errorsWhileSendingStayInside() {
        val working = http
        var crashed: Throwable? = null
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { _, error -> crashed = error }
        try {
            http = Http { _, _ -> throw NoClassDefFoundError("broken platform") }
            val failing = client()
            failing.track("first", emptyMap())
            failing.flush()
            Thread.sleep(300)
            assertEquals(null, crashed)
            http = working
            assertEquals("first", sentEvents(client(), 1)[0].getString("eventName"))
        } finally {
            Thread.setDefaultUncaughtExceptionHandler(previous)
        }
    }

    @Test
    fun trackingIsCheapForTheCaller() {
        val client = client()
        client.handleLink("store://p/1?utm_source=mixa&mixa_clickId=mxFirst12345", null)
        repeat(100) { client.track("warm_up", emptyMap()) }
        val time = milliseconds {
            repeat(400) { client.track("product_view", mapOf("productId" to "SKU$it", "price" to 12)) }
        } / 400
        println("track(): $time ms per call")
        assertTrue("$time ms", time < 1)
    }
}
