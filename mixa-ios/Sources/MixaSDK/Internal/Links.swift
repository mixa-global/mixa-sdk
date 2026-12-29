import Foundation

/// Reads Mixa parameters from links and removes personal data from URLs before they are sent.
enum Links {
    typealias Params = [(key: String, value: String)]

    private static let clickKeys = [
        "mixa_clickId", "utm_mixa_clickId", "utm_clickId", "utm_clickid", "clickId", "clickid",
    ]
    private static let clickId = "^(mx[A-Za-z0-9_-]{8,64}|[a-fA-F0-9]{24})$"
    /// Links longer than this are cut before they are read. Any app can open one, on the main thread.
    static let maxLength = 8192
    private static let maxUTM = 20
    private static let standardUTM: Set = [
        "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content", "utm_id",
    ]
    /// The lengths are limited because open-ended ones take minutes on a long text without an address.
    private static let email = "(?i)[A-Z0-9._%+-]{1,64}@[A-Z0-9.-]{1,255}\\.[A-Z]{2,24}"
    private static let phone = "\\+[0-9][0-9\\s().-]{7,}[0-9]"
    private static let pathToken = "^[A-Za-z0-9_-]{32,}$"
    private static let safeKey = "(?i)^(utm_|mixa_)"
    private static let sensitiveKey =
        "(?i)^(e-?mail|email_?address|customer_?email|phone|phone_?number|tel|telephone|mobile|msisdn|"
        + "whatsapp|token|access_?token|id_?token|refresh_?token|auth|authorization|password|passwd|"
        + "pwd|pass|secret|api_?key|key|session_?id|sig|signature|otp|code|reset_?token|ssn|card|"
        + "card_?number|cc|cvv|first_?name|last_?name|full_?name|name|address|address1|address2|"
        + "street|zip|postcode|postal_?code|dob|birthday|checkout_?token|cart_?token|"
        + "state|nonce|oauth_?token|oauth_?verifier|code_?verifier|ticket|assertion|credential|"
        + "client_?secret|jwt|saml_?request|saml_?response|relay_?state|session|session_?token|"
        + "magic_?link|user|user_?name|login|pin)$"

    /// Found anywhere in a key, such as `payment_intent_client_secret` or `X-Amz-Signature`.
    private static let sensitiveWord =
        "(?i)token|secret|passw|passcode|credential|signature|verifier|e-?mail|api[_-]?key|auth[_-]?code|phone[_-]?number"
    private static let jwt = "^eyJ[A-Za-z0-9_-]+\\."

    /// Apps are also handed files, phone numbers and mail addresses. Those are private and never carry a click.
    static func isAppLink(_ url: String) -> Bool {
        url.matches("(?i)^(?!(file|content|android\\.resource)://)[a-z][a-z0-9+.-]*://")
    }

    /// `scheme://host/path`, `query` and `fragment`, each without its separator.
    private struct Parts {
        var base: String
        var query: String?
        var fragment: String?

        init(_ url: String) {
            let (beforeFragment, fragment) = url.cut(at: "#")
            let (base, query) = beforeFragment.cut(at: "?")
            self.base = base
            self.query = query.isEmpty ? nil : query
            self.fragment = fragment.isEmpty ? nil : fragment
        }

        var joined: String {
            base + (query.map { "?" + $0 } ?? "") + (fragment.map { "#" + $0 } ?? "")
        }
    }

    private static func parseQuery(_ query: String?) -> Params {
        (query ?? "").split(separator: "&").map {
            let (key, value) = String($0).cut(at: "=")
            return (decode(key), decode(value))
        }
    }

    private static func buildQuery(_ params: Params) -> String? {
        params.isEmpty ? nil : params.map { "\(encode($0.key))=\(encode($0.value))" }.joined(separator: "&")
    }

    private static func decode(_ value: String) -> String {
        let spaced = value.replacingOccurrences(of: "+", with: " ")
        return spaced.removingPercentEncoding ?? value
    }

    private static func encode(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    static func params(_ url: String) -> Params {
        parseQuery(Parts(url).query)
    }

    /// Any app can open a link, so only IDs in Mixa's own format are accepted.
    static func clickId(_ params: Params) -> String? {
        for key in clickKeys {
            if let match = params.first(where: { $0.key == key && $0.value.matches(clickId) }) { return match.value }
        }
        return nil
    }

    /// Limited in number, since they are added to every event and the server drops large events.
    static func utm(_ params: Params) -> [String: String] {
        let utm = params.filter { $0.key.hasPrefix("utm_") && !clickKeys.contains($0.key) && !$0.value.isEmpty }
        let standardFirst = utm.filter { standardUTM.contains($0.key) } + utm.filter { !standardUTM.contains($0.key) }
        var result: [String: String] = [:]
        for (key, value) in standardFirst.prefix(maxUTM) {
            result[key.clipped(64)] = redact(key, value).clipped(256)
        }
        return result
    }

    static func sanitize(_ url: String) -> String {
        var parts = Parts(url)
        parts.base = sanitizeBase(parts.base)
        parts.query = sanitizeQuery(parts.query)
        parts.fragment = parts.fragment.flatMap {
            $0.contains("=") ? sanitizeQuery($0) : decode($0).replacing(email, with: "[email]")
        }
        return parts.joined
    }

    private static func sanitizeBase(_ base: String) -> String {
        var scheme = ""
        var rest = base
        if let separator = base.range(of: "://") {
            scheme = String(base[..<separator.upperBound])
            rest = String(base[separator.upperBound...])
        }
        var segments = rest.components(separatedBy: "/")
        // The first segment is the host; drop "user:password@" from it.
        let host = segments.removeFirst().components(separatedBy: "@").last ?? ""
        return scheme + ([host] + segments.map(sanitizeSegment)).joined(separator: "/")
    }

    private static func sanitizeSegment(_ segment: String) -> String {
        if decode(segment).matches(email) { return "[email]" }
        if segment.matches(jwt) { return ":token" }
        let isToken = segment.matches(pathToken)
            && segment.matches("[0-9]")
            && segment.filter { $0 == "-" }.count < 3
        return isToken ? ":token" : segment
    }

    private static func sanitizeQuery(_ query: String?) -> String? {
        buildQuery(parseQuery(query).map { ($0.key, redact($0.key, $0.value)) })
    }

    private static func redact(_ key: String, _ value: String) -> String {
        if !key.matches(safeKey), key.matches(sensitiveKey) || key.matches(sensitiveWord) { return "[redacted]" }
        let text = value.replacing(email, with: "[email]")
        var result = ""
        var start = text.startIndex
        while let range = text.range(of: phone, options: .regularExpression, range: start..<text.endIndex) {
            result += text[start..<range.lowerBound]
            result += text[range].filter(\.isNumber).count >= 9 ? "[phone]" : text[range]
            start = range.upperBound
        }
        return result + text[start...]
    }

    static func decorate(_ url: String, clickId: String, clickedAt: Int64) -> String {
        guard url.matches("(?i)^https?://") else { return url }
        var parts = Parts(url)
        let kept = (parts.query ?? "").split(separator: "&").map(String.init).filter {
            !["mixa_clickId", "mixa_click_ts"].contains($0.cut(at: "=").0)
        }
        parts.query = (kept + ["mixa_clickId=\(clickId)", "mixa_click_ts=\(clickedAt)"]).joined(separator: "&")
        return parts.joined
    }

    /// https, or plain http to the development machine.
    static func isAllowedEventsURL(_ url: URL) -> Bool {
        guard let host = url.host, !host.isEmpty, url.query == nil, url.fragment == nil, url.user == nil else {
            return false
        }
        return url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(host))
    }
}

extension String {
    func matches(_ pattern: String) -> Bool {
        range(of: pattern, options: .regularExpression) != nil
    }

    func replacing(_ pattern: String, with replacement: String) -> String {
        replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
    }

    /// Splits at the first `separator`; the second part is empty if there is none.
    fileprivate func cut(at separator: Character) -> (String, String) {
        guard let index = firstIndex(of: separator) else { return (self, "") }
        return (String(self[..<index]), String(self[self.index(after: index)...]))
    }

    /// Cuts to `max` UTF-16 units, the unit the server counts, without splitting a character.
    func clipped(_ max: Int) -> String {
        guard utf16.count > max else { return self }
        var result = ""
        var length = 0
        for character in self {
            length += character.utf16.count
            if length > max { break }
            result.append(character)
        }
        return result
    }

    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    var nonEmpty: String? { isEmpty ? nil : self }
}
