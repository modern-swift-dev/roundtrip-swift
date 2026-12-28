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
        for name in (allHTTPHeaderFields ?? [:]).keys where !Self.neutralHeaders.contains(name.lowercased()) {
            request.setValue(nil, forHTTPHeaderField: name)
        }
        return request
    }

    private func hasOrigin(of other: URL?) -> Bool {
        guard let url, let other else {
            return false
        }
        return url.scheme?.lowercased() == other.scheme?.lowercased()
            && url.host()?.lowercased() == other.host()?.lowercased()
            && url.portOrDefault == other.portOrDefault
    }
}

private extension URL {
    var portOrDefault: Int? {
        if let port {
            return port
        }
        return switch scheme?.lowercased() {
            case "http",
                 "ws": 80
            case "https",
                 "wss": 443
            default: nil
        }
    }
}
