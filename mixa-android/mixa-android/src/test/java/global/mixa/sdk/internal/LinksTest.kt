package global.mixa.sdk.internal

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LinksTest {
    private fun clickId(url: String) = Links.clickId(Links.params(url))

    @Test
    fun readsClickIdFromEverySupportedParameter() {
        assertEquals("mxAbc_123-xyz", clickId("https://shop.com/product/1?utm_source=mixa&mixa_clickId=mxAbc_123-xyz"))
        assertEquals("64f1a2b3c4d5e6f7a8b9c0d1", clickId("https://shop.com/?utm_clickId=64f1a2b3c4d5e6f7a8b9c0d1"))
        assertEquals("mxAbc12345", clickId("store://product/SKU1?clickId=mxAbc12345#top"))
    }

    @Test
    fun ignoresForeignOrMissingClickIds() {
        assertNull(clickId("https://shop.com/?clickId=fb.1.123"))
        assertNull(clickId("https://shop.com/?mixa_clickId=<script>"))
        assertNull(clickId("https://shop.com/"))
        assertNull(clickId("mailto:a@b.com"))
        assertNull(clickId("https://shop.com/?mixa_clickId=%zz"))
    }

    @Test
    fun keepsUtmWithoutClickIds() {
        val params = Links.params("https://s.com/?utm_source=mixa&utm_campaign=summer+drop&utm_clickId=mxAbc12345&q=1")
        assertEquals(mapOf("utm_source" to "mixa", "utm_campaign" to "summer drop"), Links.utm(params))
    }

    @Test
    fun removesPersonalDataFromUrls() {
        assertEquals(
            "https://s.com/u/[email]/:token?email=%5Bredacted%5D&q=%5Bemail%5D&mixa_clickId=mxAbc12345",
            Links.sanitize(
                "https://user:pw@s.com/u/jo%40x.com/a1b2c3d4e5f6a7b8c9d0a1b2c3d4e5f6" +
                    "?email=jo@x.com&q=jo@x.com&mixa_clickId=mxAbc12345",
            ),
        )
        assertEquals("store://product/SKU-1", Links.sanitize("store://product/SKU-1"))
    }

    @Test
    fun decoratesOnlyWebLinks() {
        assertEquals(
            "https://s.com/p?a=1&mixa_clickId=mxNew12345&mixa_click_ts=5#x",
            Links.decorate("https://s.com/p?a=1&mixa_clickId=mxOld12345#x", "mxNew12345", 5),
        )
        assertEquals("tel:123", Links.decorate("tel:123", "mxNew12345", 5))
    }

    @Test
    fun allowsOnlySecureEventUrls() {
        assertTrue(Links.isAllowedEventsUrl("https://track.mixa.global"))
        assertTrue(Links.isAllowedEventsUrl("http://10.0.2.2:4100"))
        assertFalse(Links.isAllowedEventsUrl("http://track.mixa.global"))
        assertFalse(Links.isAllowedEventsUrl("nonsense"))
    }
}
