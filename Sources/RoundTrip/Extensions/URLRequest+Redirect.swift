import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

package extension URLRequest {

    /// The headers that describe the content of a request, or open a WebSocket. Any other header can
    /// identify the app or its user.
    ///
    /// `URLSession` aborts the process when a redirected handshake has no `Sec-WebSocket-Key`.
    private static let neutralHeaders: Set<String> = [
        "accept",
        "accept-encoding",
        "accept-language",
        "connection",
        "content-encoding",
        "content-language",
        "content-length",
        "content-type",
        "sec-websocket-extensions",
        "sec-websocket-key",
        "sec-websocket-version",
        "upgrade",
        "user-agent"
    ]

    /// The request to send for a redirect.
    ///
    /// A redirect to another origin keeps only the neutral headers, so that API keys, tokens and
    /// cookies stay with the server they were meant for.
    /// - parameter task: The redirected task
    /// - parameter response: The redirect response
    func redirected(from task: URLSessionTask, response: HTTPURLResponse) -> URLRequest {
        // The original request also covers a second redirect, within the other origin.
        guard !hasOrigin(of: response.url) || !hasOrigin(of: task.originalRequest?.url) else {
            return self
        }
        var request = self
        for name in (allHTTPHeaderFields ?? [:]).keys where !Self.isNeutralHeader(name) {
            request.setValue(nil, forHTTPHeaderField: name)
        }
        return request
    }

    /// Whether a header describes the content of a request, or opens a WebSocket, so any server can receive it.
    static func isNeutralHeader(_ name: String) -> Bool {
        neutralHeaders.contains(name.lowercased())
    }

    /// Whether the request goes to the scheme, host and port of a URL. A WebSocket scheme equals its HTTP one.
    func hasOrigin(of other: URL?) -> Bool {
        guard let url, let other else {
            return false
        }
        return url.httpScheme == other.httpScheme
            && url.host()?.lowercased() == other.host()?.lowercased()
            && url.portOrDefault == other.portOrDefault
    }
}

private extension URL {
    /// The lowercased scheme, with that of the HTTP handshake in place of a WebSocket scheme.
    var httpScheme: String? {
        switch scheme?.lowercased() {
            case "ws": "http"
            case "wss": "https"
            case let scheme: scheme
        }
    }

    var portOrDefault: Int? {
        if let port {
            return port
        }
        return switch httpScheme {
            case "http": 80
            case "https": 443
            default: nil
        }
    }
}
