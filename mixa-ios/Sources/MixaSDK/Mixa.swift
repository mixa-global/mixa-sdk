import Foundation
import UIKit
import os

/// Mixa attribution and commerce events.
///
/// Call ``start(_:)`` once at launch, then pass every link that opens the app to
/// ``handleDeepLink(_:referrer:)``. Everything else can be called from any thread and returns without
/// waiting for the network.
public enum Mixa {
    private static let current = Locked<MixaClient?>(nil)
    private static let logger = Logger(subsystem: "global.mixa.sdk", category: "Mixa")

    /// Starts the SDK. Call it from `App.init` or `application(_:didFinishLaunchingWithOptions:)`.
    @MainActor
    public static func start(_ config: MixaConfig) {
        guard current.value == nil else { return }
        guard config.brandId.range(of: "^[a-fA-F0-9]{24}$", options: .regularExpression) != nil else {
            logger.error("Not started: brandId must be 24 hex characters")
            return
        }
        guard Links.isAllowedEventsURL(config.eventsURL) else {
            logger.error("Not started: eventsURL must be an https URL")
            return
        }

        let logger = Self.logger
        let debug = config.debug
        let client = MixaClient(
            config: config,
            device: .current,
            directory: storageDirectory(),
            http: URLSessionHTTP(userAgent: userAgent()),
            log: { message in if debug { logger.debug("\(message, privacy: .public)") } }
        )
        current.value = client
        observeLifecycle(client)
        // Started late, for example after asking for consent: the app is already open.
        if isAppActive { client.onForeground() }
    }

    /// Reads the Mixa click from a link that opened the app. Routing stays with the app.
    ///
    /// - Returns: true if the link carried a Mixa click ID.
    @discardableResult
    public static func handleDeepLink(_ url: URL, referrer: URL? = nil) -> Bool {
        client?.handleLink(url.absoluteString, referrer: referrer?.absoluteString) ?? false
    }

    /// For UIKit apps: pass the activity from `scene(_:continue:)` or the scene's connection options.
    @discardableResult
    public static func handleDeepLink(_ activity: NSUserActivity) -> Bool {
        guard activity.activityType == NSUserActivityTypeBrowsingWeb, let url = activity.webpageURL else {
            return false
        }
        return handleDeepLink(url, referrer: activity.referrerURL)
    }

    /// Tracks a screen. `name` is also attached to the events that follow it.
    public static func screen(_ name: String, properties: [String: Any] = [:]) {
        client?.screen(name, properties: properties)
    }

    public static func track(_ event: MixaEvent, properties: [String: Any] = [:]) {
        client?.track(event.rawValue, properties: properties)
    }

    /// Tracks a custom event.
    public static func track(_ name: String, properties: [String: Any] = [:]) {
        client?.track(name, properties: properties)
    }

    /// Links activity to a logged-in customer. Use an opaque ID, not an email or phone number.
    /// `email` and `phone` in `traits` are hashed with SHA-256 on the device.
    public static func identify(_ userId: String, traits: [String: Any] = [:]) {
        client?.identify(userId, traits: traits)
    }

    /// Reports an order from the app. Mixa keeps it pending until your server or an admin confirms it.
    /// If your server already posts orders to the Mixa webhook, send it ``clickId`` instead.
    ///
    /// - Parameter completion: Called on the main actor.
    public static func trackOrder(
        _ order: MixaOrder,
        completion: (@MainActor @Sendable (MixaOrderResult) -> Void)? = nil
    ) {
        let deliver: @Sendable (MixaOrderResult) -> Void = { result in
            guard let completion else { return }
            Task { @MainActor in completion(result) }
        }
        guard let client else {
            deliver(MixaOrderResult(accepted: false, message: "Mixa is not started"))
            return
        }
        client.trackOrder(order, onResult: deliver)
    }

    /// Active click ID, or nil. Send it to your server with the order.
    public static var clickId: String? { client?.clickId }

    public static var attribution: MixaAttribution? { client?.attribution }

    public static func clearClickId() {
        client?.clearClickId()
    }

    /// Adds the active click to a link to your own website, so attribution survives a web view or browser.
    public static func decorate(_ url: URL) -> URL {
        client?.decorate(url) ?? url
    }

    /// Current consent, or nil before ``start(_:)``.
    public static var consent: MixaConsent? { current.value?.currentConsent }

    /// The choice is remembered and overrides ``MixaConfig/consent`` on later launches.
    public static func setConsent(_ consent: MixaConsent) {
        client?.setConsent(consent)
    }

    /// Sends queued events now. Not normally needed.
    public static func flush() {
        client?.flush()
    }

    /// Denies consent and deletes everything the SDK stored on this device.
    public static func forget() {
        client?.forget()
    }

    private static var client: MixaClient? {
        let client = current.value
        if client == nil { logger.warning("Ignored: call Mixa.start() at launch first") }
        return client
    }

    // MARK: - Platform

    /// False in extensions, which have no shared application, and before the app has finished launching.
    @MainActor
    private static var isAppActive: Bool {
        let shared = NSSelectorFromString("sharedApplication")
        guard Bundle.main.bundleURL.pathExtension != "appex", UIApplication.responds(to: shared) else { return false }
        let application = UIApplication.perform(shared)?.takeUnretainedValue() as? UIApplication
        return application?.applicationState == .active
    }

    @MainActor
    private static func observeLifecycle(_ client: MixaClient) {
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            client.onForeground()
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            sendBeforeSuspension(client)
        }
    }

    /// Asks iOS for time to finish sending. Unlike `beginBackgroundTask` this also works in extensions.
    private static func sendBeforeSuspension(_ client: MixaClient) {
        let done = DispatchSemaphore(value: 0)
        client.onBackground { done.signal() }
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Send Mixa events") { expired in
            if expired {
                done.signal()
            } else {
                _ = done.wait(timeout: .now() + 20)
            }
        }
    }

    /// Kept out of backups, so a restored phone gets its own visitor ID.
    private static func storageDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var directory = base.appendingPathComponent("global.mixa.sdk", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        return directory
    }

    /// Names the OS and device type in the usual form, which Mixa uses to recognise the device.
    @MainActor
    private static func userAgent() -> String {
        let device = UIDevice.current
        let version = device.systemVersion.replacingOccurrences(of: ".", with: "_")
        let platform = device.userInterfaceIdiom == .pad
            ? "iPad; CPU OS \(version) like Mac OS X"
            : "iPhone; CPU iPhone OS \(version) like Mac OS X"
        return "Mozilla/5.0 (\(platform)) MixaSDK/\(MixaClient.sdkVersion) Mobile"
    }
}

extension DeviceInfo {
    @MainActor
    static var current: DeviceInfo {
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: system.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return DeviceInfo(
            type: UIDevice.current.userInterfaceIdiom == .pad ? "tablet" : "mobile",
            osVersion: UIDevice.current.systemVersion,
            model: model,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        )
    }
}
