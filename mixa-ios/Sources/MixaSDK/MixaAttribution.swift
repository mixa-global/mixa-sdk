import Foundation

/// Attribution context at one moment. `clickId` is nil without an active Mixa click.
public struct MixaAttribution: Sendable {
    public let clickId: String?
    public let clickedAt: Date?
    public let utm: [String: String]
    public let visitorId: String
    public let sessionId: String
}
