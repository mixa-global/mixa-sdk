import Foundation

/// Everything the SDK remembers between launches, apart from the delivery queues.
struct State: Codable {
    struct SentOrder: Codable {
        var key: String
        var clickId: String?
    }

    var visitorId = newId("v")
    var sessionId = newId("s")
    var sessionExpiresAt: Int64 = 0
    var clickId: String?
    var clickedAt: Int64 = 0
    var landingURL: String?
    var landingReferrer: String?
    /// Last click reported to the server.
    var reportedClickId: String?
    var utm: [String: String] = [:]
    var utmAt: Int64 = 0
    var orders: [SentOrder] = []
}

extension State {
    /// A field that is missing or unreadable keeps its default, so that updating the SDK (or going back to an
    /// older version) does not lose the visitor and their click.
    init(from decoder: Decoder) throws {
        self.init()
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, into value: inout Value) {
            if let found = try? saved.decode(Value.self, forKey: key) { value = found }
        }
        read(.visitorId, into: &visitorId)
        read(.sessionId, into: &sessionId)
        read(.sessionExpiresAt, into: &sessionExpiresAt)
        read(.clickId, into: &clickId)
        read(.clickedAt, into: &clickedAt)
        read(.landingURL, into: &landingURL)
        read(.landingReferrer, into: &landingReferrer)
        read(.reportedClickId, into: &reportedClickId)
        read(.utm, into: &utm)
        read(.utmAt, into: &utmAt)
        read(.orders, into: &orders)
    }
}

/// Contents of the state file. Without consent only the choice itself may be stored.
struct StoredState: Codable {
    /// Set only by an explicit `setConsent` call.
    var consent: MixaConsent?
    var state: State?
}

extension StoredState {
    init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        // Read separately: a damaged state must not make the SDK forget that the user said no.
        consent = try? saved.decode(MixaConsent.self, forKey: .consent)
        state = try? saved.decode(State.self, forKey: .state)
    }
}

func newId() -> String {
    UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
}

func newId(_ prefix: String) -> String {
    "\(prefix)_\(newId())"
}
