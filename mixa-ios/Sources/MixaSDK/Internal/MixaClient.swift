import CryptoKit
import Foundation

struct DeviceInfo: Sendable {
    var type: String
    var osVersion: String
    var model: String
    var appVersion: String?
}

/// The SDK without UIKit. `lock` guards the mutable properties; disk and queue work happens on `worker`,
/// so callers never wait for the disk or the network.
final class MixaClient: @unchecked Sendable {
    static let sdkVersion = "1.0.0"

    private static let sessionLength: Int64 = 30 * 60 * 1000
    private static let maxEventBytes = 32 * 1024
    private static let sha256Pattern = "^[a-f0-9]{64}$"
    /// The server drops events whose name contains any of these.
    private static let unsafeNameCharacters = "[\\x00-\\x1f\\x7f<>\"'`\\\\]"
    private static let emailKeys: Set = ["email", "emailaddress"]
    private static let phoneKeys: Set = ["phone", "phonenumber", "mobile", "mobilenumber"]
    private static let standardEvents: Set = [
        "page_view", "screen_view", "app_open", "product_view", "collection_view", "add_to_cart",
        "remove_from_cart", "checkout_started", "begin_checkout", "checkout_completed", "coupon_applied",
        "purchase", "refund", "button_click", "search", "click", "affiliate_click", "creator_link_click",
        "identify", "custom",
    ]

    private let config: MixaConfig
    private let device: DeviceInfo
    private let shopUrl: String?
    private let attributionLength: Int64
    private let clock: @Sendable () -> Int64
    private let log: @Sendable (String) -> Void

    private let worker = DispatchQueue(label: "global.mixa.sdk", qos: .utility)
    private let events: DeliveryQueue
    /// Clicks and orders. Stored as the path, a newline, then the JSON body.
    private let requests: DeliveryQueue

    private let stateFile: URL
    /// False if a saved state exists but cannot be read, as before the first unlock after a restart.
    /// Writing then would replace the visitor and their click.
    private let canSave: Bool

    private let lock = NSRecursiveLock()
    private var state: State
    private var consent: MixaConsent
    private var chosenConsent: MixaConsent?
    private var screenName: String?
    private var appOpenSent = false
    /// Link that opened the app; attached to the next event as its landing page.
    private var pendingLink: (url: String, referrer: String?)?

    init(
        config: MixaConfig,
        device: DeviceInfo,
        directory: URL,
        http: HTTPClient,
        log: @escaping @Sendable (String) -> Void,
        clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.config = config
        self.device = device
        self.log = log
        self.clock = clock
        shopUrl = config.shopUrl?.trimmed.nonEmpty
        attributionLength = Int64(min(max(config.attributionDays, 1), 365)) * 24 * 60 * 60 * 1000

        stateFile = directory.appendingPathComponent("state.json")
        let data = try? Data(contentsOf: stateFile)
        canSave = data != nil || !FileManager.default.fileExists(atPath: stateFile.path)
        let stored = data.flatMap { try? JSONDecoder().decode(StoredState.self, from: $0) }
        state = stored?.state ?? State()
        chosenConsent = stored?.consent
        consent = stored?.consent ?? config.consent

        let baseURL = config.eventsURL
        events = DeliveryQueue(
            directory: directory.appendingPathComponent("events", isDirectory: true),
            maxItems: 500, maxBatch: 20, worker: worker, clock: clock, log: log
        ) { bodies, completion in
            let body = Data(#"{"events":["#.utf8) + Data(bodies.joined(separator: Data(",".utf8))) + Data("]}".utf8)
            http.post(baseURL.appendingPathComponent("v1/batch"), body: body, completion: completion)
        }
        requests = DeliveryQueue(
            directory: directory.appendingPathComponent("requests", isDirectory: true),
            maxItems: 100, maxBatch: 1, worker: worker, clock: clock, log: log
        ) { bodies, completion in
            let parts = bodies[0].split(separator: UInt8(ascii: "\n"), maxSplits: 1)
            // A file that is not in the stored format can never be delivered.
            guard parts.count == 2 else { return completion(HTTPResult(status: 400)) }
            let path = String(decoding: parts[0], as: UTF8.self)
            http.post(baseURL.appendingPathComponent(path), body: Data(parts[1]), completion: completion)
        }

        let granted = consent == .granted
        worker.async { [events, requests] in
            events.load()
            requests.load()
            if !granted {
                events.clear()
                requests.clear()
            }
        }
        log("Started \(Self.sdkVersion), consent \(consent.rawValue), sending to \(baseURL)")
    }

    // MARK: - Lifecycle

    func onForeground() {
        let openedAt = clock()
        // iOS may deliver the link that opened the app just after it becomes active. Waiting briefly lets
        // app_open carry that click.
        worker.asyncAfter(deadline: .now() + 1) { [weak self] in self?.trackAppOpen(at: openedAt) }
        worker.async { [events, requests] in
            events.setForeground(true)
            requests.setForeground(true)
        }
    }

    /// - Parameter completion: Called when there is nothing left to send or sending failed.
    func onBackground(completion: @escaping @Sendable () -> Void) {
        trackAppOpen(at: clock())
        worker.async { [events, requests] in
            events.setForeground(false)
            requests.setForeground(false)
            requests.send { events.send(completion: completion) }
        }
    }

    func flush() {
        worker.async { [events, requests] in
            events.send()
            requests.send()
        }
    }

    private func trackAppOpen(at timestamp: Int64) {
        lock.withLock {
            guard !appOpenSent else { return }
            appOpenSent = true
            track("app_open", properties: [:], timestamp: timestamp)
        }
    }

    // MARK: - Attribution

    func handleLink(_ url: String, referrer: String?) -> Bool {
        lock.withLock {
            let url = url.clipped(Links.maxLength)
            guard Links.isAppLink(url) else { return false }
            let params = Links.params(url)
            let link = Links.sanitize(url).clipped(2048)
            let source = referrer.map { Links.sanitize($0.clipped(Links.maxLength)).clipped(2048) }
            pendingLink = (link, source)

            let now = clock()
            let utm = Links.utm(params)
            if !utm.isEmpty {
                state.utm = utm
                state.utmAt = now
            }

            let clickId = Links.clickId(params)
            // The last link wins. Opening the same link again does not extend its lifetime.
            if let clickId, clickId != activeClickId() {
                let clickedAt = params.first { $0.key == "mixa_click_ts" }.flatMap { Int64($0.value) }
                state.clickId = clickId
                state.clickedAt = clickedAt.flatMap { (now - attributionLength...now).contains($0) ? $0 : nil } ?? now
                state.landingURL = link
                state.landingReferrer = source
                log("Click captured: \(clickId)")
            }
            save()
            reportClick()
            trackAppOpen(at: now)
            return clickId != nil
        }
    }

    var clickId: String? {
        lock.withLock { activeClickId() }
    }

    var attribution: MixaAttribution {
        lock.withLock {
            let clickId = activeClickId()
            return MixaAttribution(
                clickId: clickId,
                clickedAt: clickId == nil ? nil : Date(timeIntervalSince1970: Double(state.clickedAt) / 1000),
                utm: activeUTM(),
                visitorId: state.visitorId,
                sessionId: activeSessionId()
            )
        }
    }

    func clearClickId() {
        lock.withLock {
            removeClick()
            save()
        }
    }

    func decorate(_ url: URL) -> URL {
        lock.withLock {
            guard let clickId = activeClickId() else { return url }
            return URL(string: Links.decorate(url.absoluteString, clickId: clickId, clickedAt: state.clickedAt)) ?? url
        }
    }

    private func activeClickId() -> String? {
        if state.clickId != nil, clock() - state.clickedAt > attributionLength {
            removeClick()
            save()
        }
        return state.clickId
    }

    private func removeClick() {
        state.clickId = nil
        state.clickedAt = 0
        state.landingURL = nil
        state.landingReferrer = nil
    }

    private func activeUTM() -> [String: String] {
        if clock() - state.utmAt > attributionLength { state.utm = [:] }
        return state.utm
    }

    private func activeSessionId() -> String {
        let now = clock()
        let remaining = state.sessionExpiresAt - now
        if !(1...Self.sessionLength).contains(remaining) { state.sessionId = newId("s") }
        // Extending at most once a minute avoids a disk write for every event.
        if !(Self.sessionLength - 60_000...Self.sessionLength).contains(remaining) {
            state.sessionExpiresAt = now + Self.sessionLength
            save()
        }
        return state.sessionId
    }

    /// Tells Mixa once per click that the shopper landed in the app.
    private func reportClick() {
        guard consent == .granted, let clickId = activeClickId(), state.reportedClickId != clickId else { return }
        var body = commonFields()
        body["clickId"] = clickId
        body["landingUrl"] = state.landingURL
        body["referrer"] = state.landingReferrer
        body["timestamp"] = clock()
        body["visitorId"] = state.visitorId
        body["sessionId"] = activeSessionId()
        guard let data = encode(body) else { return }
        state.reportedClickId = clickId
        save()
        worker.async { [requests] in requests.add(Data("/v1/click\n".utf8) + data, immediate: true) }
    }

    // MARK: - Events

    func screen(_ name: String, properties: [String: Any]) {
        lock.withLock {
            screenName = name.trimmed.clipped(255).nonEmpty
            track("screen_view", properties: properties)
        }
    }

    func track(_ name: String, properties: [String: Any], userId: String? = nil, timestamp: Int64? = nil) {
        lock.withLock {
            guard consent == .granted else { return }
            let clickId = activeClickId()
            if config.affiliateOnly, clickId == nil { return }

            let type = Self.standardEvents.contains(name.lowercased()) ? name.lowercased() : nil
            let customName = name.replacing(Self.unsafeNameCharacters, with: "").trimmed.clipped(120)
            if type == nil, customName.isEmpty { return log("Ignored an event without a name") }

            var props: [String: Any] = activeUTM()
            var values = JSONValues()
            for (key, value) in properties { props[key] = values.convert(value) }

            let id = newId()
            var event = commonFields()
            event["eventType"] = type ?? "custom"
            event["eventName"] = type == nil ? customName : nil
            event["eventId"] = id
            event["idempotencyKey"] = id
            event["schemaVersion"] = 1
            event["visitorId"] = state.visitorId
            event["sessionId"] = activeSessionId()
            event["clickId"] = clickId
            event["userId"] = userId?.clipped(128)
            event["timestamp"] = timestamp ?? clock()
            event["url"] = pendingLink?.url
            event["referrer"] = pendingLink?.referrer
            event["pageName"] = screenName
            event["screenName"] = screenName
            event["properties"] = props
            event["metadata"] = metadata()
            pendingLink = nil

            guard let data = encode(event) else { return }
            // The server silently discards larger events.
            if data.count > Self.maxEventBytes { return log("Dropped \(name): larger than 32 KB") }
            log("Queued \(type ?? customName)")
            worker.async { [events] in events.add(data) }
        }
    }

    func identify(_ userId: String, traits: [String: Any]) {
        var safe: [String: Any] = [:]
        for (key, value) in traits {
            let name = key.lowercased().filter { $0.isLetter || $0.isNumber }
            if Self.emailKeys.contains(name) {
                safe["email_sha256"] = Self.hash("\(value)".trimmed.lowercased())
            } else if Self.phoneKeys.contains(name) {
                let text = "\(value)"
                let digits = text.filter { ("0"..."9").contains($0) }
                safe["phone_sha256"] = Self.hash(text.matches(Self.sha256Pattern) ? text : digits)
            } else {
                safe[key] = value
            }
        }
        track("identify", properties: safe, userId: userId.trimmed.nonEmpty)
    }

    private static func hash(_ value: String) -> String? {
        if value.isEmpty { return nil }
        if value.matches(sha256Pattern) { return value }
        return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Orders

    func trackOrder(_ order: MixaOrder, onResult: @escaping @Sendable (MixaOrderResult) -> Void) {
        guard let result = lock.withLock({ enqueue(order, onResult) }) else { return }
        log("Order not sent: \(result.message ?? "")")
        onResult(result)
    }

    /// Returns a result if the order was not queued; otherwise `onResult` is called later.
    private func enqueue(
        _ order: MixaOrder,
        _ onResult: @escaping @Sendable (MixaOrderResult) -> Void
    ) -> MixaOrderResult? {
        func invalid(_ message: String) -> MixaOrderResult { MixaOrderResult(accepted: false, message: message) }

        let number = order.orderNumber.trimmed
        let currency = order.currency.trimmed.uppercased()
        let coupon = order.couponCode?.trimmed.nonEmpty?.clipped(64)
        let clickId = activeClickId()
        guard consent == .granted else { return invalid("Consent not granted") }
        // Without a shop the server answers "ok" but never saves the order.
        guard let shopUrl else { return invalid("Set shopUrl in MixaConfig to track orders") }
        guard (1...64).contains(number.utf16.count) else { return invalid("orderNumber must have 1 to 64 characters") }
        guard order.orderValue.isFinite, order.orderValue > 0 else {
            return invalid("orderValue must be greater than 0")
        }
        guard currency.matches("^[A-Z]{3}$") else { return invalid("currency must be a 3-letter ISO 4217 code") }
        guard order.items.allSatisfy({ $0.quantity >= 1 && $0.price.isFinite && $0.price >= 0 }) else {
            return invalid("Each item needs quantity >= 1 and price >= 0")
        }
        guard clickId != nil || coupon != nil else { return invalid("No Mixa click or coupon on this order") }

        let key = "order_\(shopUrl)_\(number)".clipped(128)
        if state.orders.contains(where: { $0.key == key }) {
            return MixaOrderResult(accepted: true, deduplicated: true, message: "Already tracked")
        }

        let utm = activeUTM()
        var metadata = metadata()
        metadata["repeatOrder"] = clickId != nil && state.orders.contains { $0.clickId == clickId }
        metadata["eventId"] = key

        var body = commonFields()
        body["orderNumber"] = number
        body["orderValue"] = order.orderValue
        body["currency"] = currency
        body["clickId"] = clickId
        body["couponCode"] = coupon
        body["utmSource"] = utm["utm_source"]?.clipped(64)
        body["utmMedium"] = utm["utm_medium"]?.clipped(64)
        body["utmCampaign"] = utm["utm_campaign"]?.clipped(128)
        body["visitorId"] = state.visitorId
        body["sessionId"] = activeSessionId()
        body["timestamp"] = clock()
        body["idempotencyKey"] = key
        body["metadata"] = metadata
        if !order.items.isEmpty { body["lineItems"] = order.items.prefix(100).map(lineItem) }
        guard let data = encode(body) else { return invalid("The order could not be encoded") }

        state.orders = (state.orders + [State.SentOrder(key: key, clickId: clickId)]).suffix(50)
        save()
        log("Order \(number) queued")

        worker.async { [self] in
            requests.add(Data("/v1/order\n".utf8) + data, immediate: true) { [weak self] delivery in
                switch delivery {
                case .delivered:
                    onResult(MixaOrderResult(accepted: true))
                case .queued:
                    onResult(MixaOrderResult(accepted: false, queued: true, message: "Will retry"))
                case .rejected:
                    self?.forgetOrder(key)
                    onResult(MixaOrderResult(accepted: false, message: "Mixa rejected the order"))
                }
            }
        }
        return nil
    }

    private func forgetOrder(_ key: String) {
        lock.withLock {
            state.orders.removeAll { $0.key == key }
            save()
        }
    }

    private func lineItem(_ item: MixaOrder.Item) -> [String: Any] {
        var json: [String: Any] = [
            "title": item.title.clipped(255), "quantity": item.quantity, "price": item.price,
        ]
        json["productId"] = item.productId?.clipped(128)
        json["sku"] = item.sku?.clipped(128)
        json["variantId"] = item.variantId?.clipped(128)
        json["vendor"] = item.vendor?.clipped(128)
        return json
    }

    // MARK: - Consent

    var currentConsent: MixaConsent {
        lock.withLock { consent }
    }

    func setConsent(_ value: MixaConsent) {
        lock.withLock {
            consent = value
            chosenConsent = value
            save()
            log("Consent \(value.rawValue)")
            if value == .granted {
                // A click captured while consent was pending is only in memory until now.
                reportClick()
            } else {
                worker.async { [events, requests] in
                    events.clear()
                    requests.clear()
                }
            }
        }
    }

    func forget() {
        lock.withLock {
            state = State()
            pendingLink = nil
            setConsent(.denied)
        }
    }

    // MARK: - Helpers

    private func save() {
        guard canSave else { return }
        let stored = StoredState(consent: chosenConsent, state: consent == .granted ? state : nil)
        worker.async { [stateFile, log] in
            do {
                try JSONEncoder().encode(stored).write(to: stateFile, options: .atomic)
            } catch {
                log("Could not save state: \(error)")
            }
        }
    }

    private func commonFields() -> [String: Any] {
        var fields: [String: Any] = ["brandId": config.brandId, "platform": "ios", "sdkVersion": Self.sdkVersion]
        fields["shopId"] = config.shopId?.clipped(128)
        fields["shopUrl"] = shopUrl?.clipped(255)
        fields["appVersion"] = device.appVersion?.clipped(32)
        return fields
    }

    private func metadata() -> [String: Any] {
        var metadata: [String: Any] = [
            "device": ["type": device.type, "os": "iOS", "osVersion": device.osVersion, "model": device.model]
        ]
        if config.testMode { metadata["test"] = true }
        return metadata
    }

    private func encode(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: .withoutEscapingSlashes)
    }
}

/// Turns event properties into JSON. Values JSON cannot represent, such as NaN, are left out rather than
/// failing the event, and so is anything nested without end.
private struct JSONValues {
    private static let maxDepth = 10
    private var remaining = 10_000

    mutating func convert(_ value: Any, depth: Int = 0) -> Any? {
        guard depth <= Self.maxDepth, remaining > 0 else { return nil }
        remaining -= 1
        switch value {
        case let string as String:
            return string
        case let number as NSNumber:
            return number.doubleValue.isFinite ? number : nil
        // Foundation collections come first: converting them to Swift ones copies everything inside.
        case let dictionary as NSDictionary:
            var result: [String: Any] = [:]
            for (key, item) in dictionary { result["\(key)"] = convert(item, depth: depth + 1) }
            return result
        case let array as NSArray:
            var result: [Any] = []
            for item in array { if let item = convert(item, depth: depth + 1) { result.append(item) } }
            return result
        case Optional<Any>.none, is NSNull:
            return nil
        default:
            return String(describing: value)
        }
    }
}
