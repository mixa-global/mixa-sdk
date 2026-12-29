import Foundation
import Testing
@testable import MixaSDK

/// Any app or website can open a link in the host app, and the app can pass any property. Neither may
/// freeze it, crash it or stop its tracking.
@Suite(.serialized)
final class HostileInputTests {
    private final class Server: HTTPClient, @unchecked Sendable {
        let events = Locked<[[String: Any]]>([])

        func post(_ url: URL, body: Data, completion: @escaping @Sendable (HTTPResult) -> Void) {
            let json = try! JSONSerialization.jsonObject(with: body) as! [String: Any]
            events.value += json["events"] as? [[String: Any]] ?? []
            DispatchQueue.global().async { completion(HTTPResult(status: 202)) }
        }
    }

    private let server = Server()
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func client(consent: MixaConsent = .granted) -> MixaClient {
        MixaClient(
            config: MixaConfig(
                brandId: "0123456789abcdef01234567", eventsURL: URL(string: "https://test.mixa")!, consent: consent
            ),
            device: DeviceInfo(type: "mobile", osVersion: "18.0", model: "iPhone", appVersion: "1.0"),
            directory: directory, http: server, log: { _ in }
        )
    }

    private func milliseconds(_ work: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        work()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private func sentEvents(_ client: MixaClient, _ count: Int) async throws -> [[String: Any]] {
        client.flush()
        for _ in 0..<400 where server.events.value.count < count { try await Task.sleep(nanoseconds: 5_000_000) }
        try #require(server.events.value.count == count)
        return server.events.value
    }

    @Test(arguments: ["a", "a.", "a@", "a@a.", "+123456789012 ", "+1(", "%2B1234567890%20", "/a", "&utm_a=1"])
    func longLinksDoNotBlockTheApp(_ unit: String) {
        let client = client()
        let link = "store://product/1?q=" + String(repeating: unit, count: 60_000 / unit.count)
        let time = milliseconds { _ = client.handleLink(link, referrer: link) }
        print("link of \(unit): \(time) ms")
        #expect(time < 1000)
    }

    @Test func manyUTMParametersDoNotStopTracking() async throws {
        let client = client()
        let utm = (0..<300).map { "utm_x\($0)=" + String(repeating: "v", count: 10) }.joined(separator: "&") + "&utm_source=mixa"
        _ = client.handleLink("store://home?mixa_clickId=mxFirst12345&\(utm)", referrer: nil)
        client.track("after", properties: [:])
        let event = try await sentEvents(client, 2).last!
        #expect(event["clickId"] as? String == "mxFirst12345")
        let properties = event["properties"] as? [String: Any]
        #expect(properties?["utm_source"] as? String == "mixa")
        #expect(properties?.count == 20)
    }

    @Test func endlesslyNestedPropertiesDoNotCrash() async throws {
        let loop = NSMutableDictionary()
        loop["self"] = loop
        loop["name"] = "x"
        let client = client()
        client.track("loop", properties: ["loop": loop, "price": 5])
        let event = try await sentEvents(client, 1)[0]
        #expect((event["properties"] as? [String: Any])?["price"] as? Int == 5)
    }

    @Test func signInLinksDoNotLeakCredentials() {
        let link = Links.sanitize(
            "store://oauth?state=S3CRET&nonce=S3CRET&oauth_token=S3CRET&oauth_verifier=S3CRET&ticket=S3CRET"
                + "&client_secret=S3CRET&jwt=S3CRET&SAMLResponse=S3CRET&magic_link=S3CRET&username=S3CRET&pin=S3CRET"
        )
        #expect(!link.contains("S3CRET"))
    }

    /// Payment and sign-in providers return to the app with links like these.
    @Test func providerLinksDoNotLeakCredentials() {
        let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJTM0NSRVQifQ.S3CRET-a-b-c_d"
        for link in [
            "store://pay?payment_intent_client_secret=S3CRET&setup_intent_client_secret=S3CRET",
            "store://login?invite_token=S3CRET&access-token=S3CRET&auth_code=S3CRET&authCode=S3CRET",
            "https://s.com/f?X-Amz-Signature=S3CRET&new_password=S3CRET&x-api-key=S3CRET",
            "https://s.com/verify/\(jwt)",
        ] {
            #expect(!Links.sanitize(link).contains("S3CRET"))
        }
        let shop = "https://s.com/books/a-very-long-product-name-for-2026?author=Ann&size=M&color=red&page=2"
        #expect(Links.sanitize(shop) == shop)
    }

    /// iOS also hands an app the files it opens as a URL.
    @Test func onlyAppAndWebLinksAreRecorded() async throws {
        let client = client()
        for link in [
            "tel:+971501234567", "mailto:jo@x.com?subject=S3CRET", "content://media/S3CRET.pdf",
            "file:///private/Passport-S3CRET.pdf", "FILE:///S3CRET", "geo:25.2,55.3", "data:text/plain,S3CRET",
        ] {
            #expect(!client.handleLink(link, referrer: nil))
        }
        client.track("after", properties: [:])
        #expect(try await sentEvents(client, 1)[0]["url"] == nil)
    }

    @Test func emailAndPhoneTraitsAreHashedHoweverTheyAreSpelled() async throws {
        let client = client()
        client.identify("c1", traits: ["Email": "jo@x.com", "Phone-Number": "+971 50 123 4567", "plan": "gold"])
        let properties = try await sentEvents(client, 1)[0]["properties"] as? [String: Any]
        #expect(Set(properties?.keys.map { $0 } ?? []) == ["email_sha256", "phone_sha256", "plan"])
    }

    /// A later version may add or drop fields; an update must not lose the click or the consent.
    @Test func stateFromAnotherVersionIsKept() {
        let file = directory.appendingPathComponent("state.json")
        let state = """
        {"consent":"granted","state":{"visitorId":"v_old","clickId":"mxOld1234567",\
        "clickedAt":\(Int64(Date().timeIntervalSince1970 * 1000) - 1000),"fromTheFuture":{"a":1}}}
        """
        try? Data(state.utf8).write(to: file)
        let client = client(consent: .pending)
        #expect(client.currentConsent == .granted)
        #expect(client.clickId == "mxOld1234567")
        #expect(client.attribution.visitorId == "v_old")
    }

    @Test func trackingIsCheapForTheCaller() {
        let client = client()
        _ = client.handleLink("store://p/1?utm_source=mixa&mixa_clickId=mxFirst12345", referrer: nil)
        client.track("warm_up", properties: [:])
        let time = milliseconds {
            for index in 0..<400 { client.track("product_view", properties: ["productId": "SKU\(index)", "price": 12]) }
        } / 400
        print("track(): \(time) ms per call")
        #expect(time < 1)
    }
}
