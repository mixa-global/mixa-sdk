import Foundation
import Testing
@testable import MixaSDK

private typealias JSON = [String: Any]

private final class FakeServer: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var received: [(path: String, body: Data)] = []
    private var responder: @Sendable (String, String) -> Int = { _, _ in 202 }

    func respond(_ responder: @escaping @Sendable (_ path: String, _ body: String) -> Int) {
        lock.withLock { self.responder = responder }
    }

    func reset() { lock.withLock { received = [] } }

    func post(_ url: URL, body: Data, completion: @escaping @Sendable (HTTPResult) -> Void) {
        let status = lock.withLock {
            received.append((url.path, body))
            return responder(url.path, String(decoding: body, as: UTF8.self))
        }
        DispatchQueue.global().async { completion(HTTPResult(status: status)) }
    }

    var count: Int { lock.withLock { received.count } }

    func bodies(_ path: String) -> [JSON] {
        lock.withLock { received }.filter { $0.path == path }.map {
            try! JSONSerialization.jsonObject(with: $0.body) as! JSON
        }
    }

    var batches: [[JSON]] { bodies("/v1/batch").map { $0["events"] as! [JSON] } }
    var events: [JSON] { batches.flatMap { $0 } }

    func event(_ type: String) -> JSON? { events.first { $0["eventType"] as? String == type } }
}

final class MixaClientTests {
    private let server = FakeServer()
    private let now = Locked<Int64>(1_800_000_000_000)
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let day: Int64 = 24 * 60 * 60 * 1000
    private let link = "https://shop.com/product/1?utm_source=mixa&mixa_clickId=mxFirst12345"

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func client(
        shopUrl: String? = "shop.com",
        consent: MixaConsent = .granted,
        affiliateOnly: Bool = false
    ) -> MixaClient {
        MixaClient(
            config: MixaConfig(
                brandId: "0123456789abcdef01234567",
                shopUrl: shopUrl,
                eventsURL: URL(string: "https://test.mixa")!,
                consent: consent,
                affiliateOnly: affiliateOnly
            ),
            device: DeviceInfo(type: "mobile", osVersion: "18.0", model: "iPhone", appVersion: "1.4.2"),
            directory: directory,
            http: server,
            log: { _ in },
            clock: { [now] in now.value }
        )
    }

    private func wait(_ what: Comment, until condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() { try await Task.sleep(nanoseconds: 5_000_000) }
        try #require(condition(), what)
    }

    /// Lets queued background work finish when the test expects nothing to happen.
    private func settle() async throws { try await Task.sleep(nanoseconds: 200_000_000) }

    /// Waits for the state file, which the next launch reads.
    private func waitForState(_ text: String) async throws {
        let file = directory.appendingPathComponent("state.json")
        try await wait("saved state with \(text)") {
            (try? String(contentsOf: file, encoding: .utf8))?.contains(text) == true
        }
    }

    private func order(_ client: MixaClient, _ number: String, coupon: String? = nil) async -> MixaOrderResult {
        await withCheckedContinuation { continuation in
            client.trackOrder(
                MixaOrder(orderNumber: number, orderValue: 120.5, currency: "aed", couponCode: coupon)
            ) { continuation.resume(returning: $0) }
        }
    }

    @Test func linkIsReportedOnceAndAttachedToEvents() async throws {
        let client = client()
        client.onForeground()
        #expect(client.handleLink(link, referrer: "https://links.mixa.global/PCvXd"))
        _ = client.handleLink(link, referrer: nil)
        client.screen("Today", properties: [:])
        client.screen("Home", properties: ["price": 9.5, "bad": Double.nan, "tags": ["a", "b"]])
        client.flush()
        try await wait("three events") { self.server.events.count == 3 }

        #expect(server.bodies("/v1/click").count == 1)
        let click = try #require(server.bodies("/v1/click").first)
        #expect(click["clickId"] as? String == "mxFirst12345")
        #expect(click["platform"] as? String == "ios")
        #expect(click["referrer"] as? String == "https://links.mixa.global/PCvXd")

        let open = try #require(server.event("app_open"))
        #expect(open["clickId"] as? String == "mxFirst12345")
        #expect((open["url"] as? String)?.hasPrefix("https://shop.com/product/1") == true)
        #expect((open["properties"] as? JSON)?["utm_source"] as? String == "mixa")

        let screen = try #require(server.events.first { $0["pageName"] as? String == "Home" })
        #expect(screen["url"] == nil)
        #expect(screen["appVersion"] as? String == "1.4.2")
        let properties = try #require(screen["properties"] as? JSON)
        #expect(properties["price"] as? Double == 9.5)
        #expect(properties["tags"] as? [String] == ["a", "b"])
        #expect(properties["bad"] == nil)
    }

    @Test func appOpenIsSentWithoutALink() async throws {
        let client = client()
        client.onForeground()
        client.onForeground()
        try await wait("app_open") { self.server.event("app_open") != nil }
        #expect(server.events.count == 1)
    }

    @Test func lastLinkWinsAndExpiresAfterThirtyDays() {
        let client = client()
        _ = client.handleLink(link, referrer: nil)
        _ = client.handleLink("store://shop?mixa_clickId=mxSecond1234", referrer: nil)
        _ = client.handleLink("store://shop", referrer: nil)
        #expect(client.clickId == "mxSecond1234")

        now.value += 29 * day
        _ = client.handleLink("store://shop?mixa_clickId=mxSecond1234", referrer: nil)
        now.value += 2 * day
        #expect(client.clickId == nil)
    }

    @Test func identitySurvivesRestartAndSessionExpires() async throws {
        let first = client()
        _ = first.handleLink(link, referrer: nil)
        let before = first.attribution
        try await waitForState(before.sessionId)

        let after = client().attribution
        #expect(before.visitorId == after.visitorId)
        #expect(before.sessionId == after.sessionId)
        #expect(after.clickId == "mxFirst12345")

        now.value += 31 * 60 * 1000
        let later = client().attribution
        #expect(before.visitorId == later.visitorId)
        #expect(before.sessionId != later.sessionId)
    }

    @Test func offlineEventsAreSentByTheNextLaunch() async throws {
        server.respond { _, _ in 0 }
        let offline = client()
        offline.track("add_to_cart", properties: [:])
        offline.flush()
        try await wait("an attempt") { self.server.count > 0 }
        try await settle()

        server.reset()
        server.respond { _, _ in 202 }
        let next = client()
        next.onForeground()
        try await wait("the stored event") { self.server.event("add_to_cart") != nil }
    }

    @Test func backgroundCompletesWhenOfflineAndOnline() async throws {
        let client = client()
        client.track("search", properties: [:])
        await withCheckedContinuation { done in client.onBackground { done.resume() } }
        #expect(server.event("search") != nil)

        server.respond { _, _ in 0 }
        client.track("search", properties: [:])
        await withCheckedContinuation { done in client.onBackground { done.resume() } }
    }

    @Test func oneRejectedEventDoesNotLoseTheOthers() async throws {
        server.respond { _, body in body.contains("poison") ? 400 : 202 }
        let client = client()
        for name in ["one", "poison", "two"] { client.track(name, properties: [:]) }
        client.flush()
        try await wait("the events one by one") { self.server.batches.filter { $0.count == 1 }.count == 3 }
        client.flush()
        try await settle()
        #expect(server.count == 4)
    }

    @Test func largeQueuesAreSplitIntoBatches() async throws {
        let client = client()
        for _ in 0..<45 { client.track("search", properties: [:]) }
        client.flush()
        try await wait("all events") { self.server.events.count == 45 }
        #expect(server.batches.allSatisfy { $0.count <= 20 })
        #expect(Set(server.events.compactMap { $0["eventId"] as? String }).count == 45)
    }

    @Test func customNamesAreMadeSafeAndOversizedEventsDropped() async throws {
        let client = client()
        client.track("Today's <deal>", properties: [:])
        client.track("huge", properties: ["text": String(repeating: "x", count: 40_000)])
        client.flush()
        try await wait("the event") { !self.server.events.isEmpty }
        try await settle()
        #expect(server.events.count == 1)
        #expect(server.events[0]["eventType"] as? String == "custom")
        #expect(server.events[0]["eventName"] as? String == "Todays deal")
    }

    @Test func identifyHashesContactDetails() async throws {
        let client = client()
        client.identify("customer_1", traits: ["email": " Jo@X.com ", "phone": "+971 50-123", "plan": "gold"])
        client.flush()
        try await wait("identify") { !self.server.events.isEmpty }
        let event = server.events[0]
        let traits = try #require(event["properties"] as? JSON)
        #expect(event["userId"] as? String == "customer_1")
        #expect(traits["email_sha256"] as? String == "7979608ae9748b0c8b47edaa1344f6e175cb02a4cecb8d6f2a7ed5e23e65abe9")
        #expect((traits["phone_sha256"] as? String)?.count == 64)
        #expect(traits["plan"] as? String == "gold")
        #expect(traits["email"] == nil && traits["phone"] == nil)
    }

    @Test func orderIsSentOnce() async throws {
        let client = client()
        _ = client.handleLink(link, referrer: nil)
        #expect(await order(client, "A-1").accepted)
        #expect(await order(client, "A-1").deduplicated)
        #expect(await order(client, "A-2").accepted)

        let orders = server.bodies("/v1/order")
        #expect(orders.map { $0["orderNumber"] as? String } == ["A-1", "A-2"])
        #expect(orders[0]["currency"] as? String == "AED")
        #expect(orders[0]["shopUrl"] as? String == "shop.com")
        #expect(orders[0]["idempotencyKey"] as? String == "order_shop.com_A-1")
        #expect((orders[0]["metadata"] as? JSON)?["repeatOrder"] as? Bool == false)
        #expect((orders[1]["metadata"] as? JSON)?["repeatOrder"] as? Bool == true)
    }

    @Test func failedOrderIsRetriedByTheNextLaunch() async throws {
        server.respond { path, _ in path == "/v1/order" ? 503 : 202 }
        let first = client()
        _ = first.handleLink(link, referrer: nil)
        #expect(await order(first, "A-1").queued)
        try await settle()

        server.reset()
        server.respond { _, _ in 200 }
        let next = client()
        next.onForeground()
        try await wait("the order") { self.server.bodies("/v1/order").count == 1 }
    }

    @Test func rejectedOrderCanBeTrackedAgain() async {
        let client = client()
        server.respond { _, _ in 400 }
        #expect(await !order(client, "A-1", coupon: "X0001").accepted)
        server.respond { _, _ in 200 }
        #expect(await order(client, "A-1", coupon: "X0001").accepted)
    }

    @Test func invalidOrdersAreRefused() async {
        #expect(await order(client(), "A-1").message == "No Mixa click or coupon on this order")
        #expect(await order(client(shopUrl: nil), "A-1", coupon: "X0001").message?.contains("shopUrl") == true)
        #expect(server.count == 0)
    }

    @Test func nothingIsSentOrStoredBeforeConsent() async throws {
        let client = client(consent: .pending)
        _ = client.handleLink(link, referrer: nil)
        client.track("search", properties: [:])
        client.flush()
        try await settle()
        #expect(server.count == 0)
        let state = try String(contentsOf: directory.appendingPathComponent("state.json"), encoding: .utf8)
        #expect(!state.contains("mxFirst"))

        client.setConsent(.granted)
        try await wait("the click") { self.server.bodies("/v1/click").count == 1 }
        try await waitForState("mxFirst12345")
        #expect(self.client(consent: .pending).clickId == "mxFirst12345")
    }

    @Test func denialAndForgetAreRemembered() async throws {
        let client = client()
        _ = client.handleLink(link, referrer: nil)
        let visitor = client.attribution.visitorId
        try await wait("the click") { self.server.count == 1 }
        server.reset()
        client.forget()
        client.track("search", properties: [:])
        client.flush()
        try await waitForState("denied")
        try await settle()

        let next = self.client()
        #expect(next.currentConsent == .denied)
        #expect(next.clickId == nil)
        #expect(next.attribution.visitorId != visitor)
        #expect(server.count == 0)
    }

    @Test func affiliateOnlyNeedsAClick() async throws {
        let client = client(affiliateOnly: true)
        client.track("search", properties: [:])
        _ = client.handleLink("store://shop?mixa_clickId=mxFirst12345", referrer: nil)
        client.track("add_to_cart", properties: [:])
        client.flush()
        try await wait("the event") { self.server.event("add_to_cart") != nil }
        #expect(server.event("search") == nil)
    }
}
