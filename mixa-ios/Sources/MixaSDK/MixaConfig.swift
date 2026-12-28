import Foundation

/// Settings for ``Mixa/start(_:)``.
public struct MixaConfig: Sendable {
    public static let productionURL = URL(string: "https://track.mixa.global")!
    public static let sandboxURL = URL(string: "https://uat-events.mixaglobal.click")!

    /// Mixa brand ID (24 hex characters). Public, safe to ship in the app.
    public var brandId: String
    /// Store domain as registered with Mixa. Required for ``Mixa/trackOrder(_:completion:)``.
    public var shopUrl: String?
    public var shopId: String?
    /// ``productionURL``, ``sandboxURL`` or your own https proxy.
    public var eventsURL: URL
    /// Used until the app calls ``Mixa/setConsent(_:)``; that choice is then remembered.
    public var consent: MixaConsent
    /// How long a click ID stays valid (1 to 365).
    public var attributionDays: Int
    /// Send events only while the user has an active Mixa click.
    public var affiliateOnly: Bool
    /// Marks events and orders with `metadata.test = true`.
    public var testMode: Bool
    /// Writes SDK activity to the console under the subsystem `global.mixa.sdk`.
    public var debug: Bool

    public init(
        brandId: String,
        shopUrl: String? = nil,
        shopId: String? = nil,
        eventsURL: URL = MixaConfig.productionURL,
        consent: MixaConsent = .granted,
        attributionDays: Int = 30,
        affiliateOnly: Bool = false,
        testMode: Bool = false,
        debug: Bool = false
    ) {
        self.brandId = brandId
        self.shopUrl = shopUrl
        self.shopId = shopId
        self.eventsURL = eventsURL
        self.consent = consent
        self.attributionDays = attributionDays
        self.affiliateOnly = affiliateOnly
        self.testMode = testMode
        self.debug = debug
    }
}

/// While consent is not ``granted``, nothing is sent and nothing but the choice itself is stored.
public enum MixaConsent: String, Sendable, Codable {
    case granted, pending, denied
}
