import Foundation

struct HTTPResult: Sendable {
    /// 0 when the request did not get a response.
    var status: Int
    var retryAfter: TimeInterval = 0
}

protocol HTTPClient: Sendable {
    func post(_ url: URL, body: Data, completion: @escaping @Sendable (HTTPResult) -> Void)
}

final class URLSessionHTTP: HTTPClient {
    private let session: URLSession

    init(userAgent: String) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = ["User-Agent": userAgent]
        session = URLSession(configuration: configuration, delegate: RedirectBlocker(), delegateQueue: nil)
    }

    func post(_ url: URL, body: Data, completion: @escaping @Sendable (HTTPResult) -> Void) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        session.dataTask(with: request) { _, response, _ in
            guard let response = response as? HTTPURLResponse else { return completion(HTTPResult(status: 0)) }
            let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 0
            completion(HTTPResult(status: response.statusCode, retryAfter: min(max(retryAfter, 0), 300)))
        }.resume()
    }
}

/// Events go only to the configured server. A redirect counts as a failure and is retried.
private final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
