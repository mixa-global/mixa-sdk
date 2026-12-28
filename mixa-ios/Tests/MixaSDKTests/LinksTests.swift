import Foundation
import Testing
@testable import MixaSDK

struct LinksTests {
    private func clickId(_ url: String) -> String? { Links.clickId(Links.params(url)) }

    @Test func readsClickIdFromEverySupportedParameter() {
        #expect(clickId("https://shop.com/product/1?utm_source=mixa&mixa_clickId=mxAbc_123-xyz") == "mxAbc_123-xyz")
        #expect(clickId("https://shop.com/?utm_clickId=64f1a2b3c4d5e6f7a8b9c0d1") == "64f1a2b3c4d5e6f7a8b9c0d1")
        #expect(clickId("store://product/SKU1?clickId=mxAbc12345#top") == "mxAbc12345")
    }

    @Test func ignoresForeignOrMissingClickIds() {
        #expect(clickId("https://shop.com/?clickId=fb.1.123") == nil)
        #expect(clickId("https://shop.com/?mixa_clickId=<script>") == nil)
        #expect(clickId("https://shop.com/") == nil)
        #expect(clickId("mailto:a@b.com") == nil)
        #expect(clickId("https://shop.com/?mixa_clickId=%zz") == nil)
    }

    @Test func keepsUTMWithoutClickIds() {
        let params = Links.params("https://s.com/?utm_source=mixa&utm_campaign=summer+drop&utm_clickId=mxAbc12345&q=1")
        #expect(Links.utm(params) == ["utm_source": "mixa", "utm_campaign": "summer drop"])
    }

    @Test func removesPersonalDataFromURLs() {
        let url = "https://user:pw@s.com/u/jo%40x.com/a1b2c3d4e5f6a7b8c9d0a1b2c3d4e5f6"
            + "?email=jo@x.com&q=jo@x.com&p=%2B971501234567&mixa_clickId=mxAbc12345"
        #expect(
            Links.sanitize(url)
                == "https://s.com/u/[email]/:token?email=%5Bredacted%5D&q=%5Bemail%5D&p=%5Bphone%5D&mixa_clickId=mxAbc12345"
        )
        #expect(Links.sanitize("store://product/SKU-1") == "store://product/SKU-1")
    }

    @Test func decoratesOnlyWebLinks() {
        #expect(
            Links.decorate("https://s.com/p?a=1&mixa_clickId=mxOld12345#x", clickId: "mxNew12345", clickedAt: 5)
                == "https://s.com/p?a=1&mixa_clickId=mxNew12345&mixa_click_ts=5#x"
        )
        #expect(Links.decorate("tel:123", clickId: "mxNew12345", clickedAt: 5) == "tel:123")
    }

    @Test func allowsOnlySecureEventURLs() {
        #expect(Links.isAllowedEventsURL(URL(string: "https://track.mixa.global")!))
        #expect(Links.isAllowedEventsURL(URL(string: "http://localhost:4100")!))
        #expect(!Links.isAllowedEventsURL(URL(string: "http://track.mixa.global")!))
        #expect(!Links.isAllowedEventsURL(URL(string: "nonsense")!))
    }
}
