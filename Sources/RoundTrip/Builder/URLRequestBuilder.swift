import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// A fluent builder pattern implementation for constructing URLRequests.
/// Supports method chaining for adding headers, query parameters, body data etc.
///
/// Example:
/// ```swift
/// let request = URLRequestBuilder()
///     .setMethod(.post)
///     .setHost("api.example.com")
///     .addHeader(.contentType(.json))
///     .build()
/// ```
public class URLRequestBuilder {

    /// The components for the query string
    var components: URLComponents

    /// Query items are accumulated separately to avoid reparsing the query on every append.
    var pendingQueryItems: [URLQueryItem]?

    /// The http Method
    var method: Method = .get

    /// The http body. Sent with the methods that carry one, see ``Method``.
    var body: Data?

    /// The Http headers
    var headers: [String: String] = [:]

    /// The service type
    var serviceType: URLRequest.NetworkServiceType = .default

    /// The cache policy
    var cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy

    /// Initializer
    public init() {
        components = URLComponents()
        components.scheme = Scheme.https.rawValue
        _ = addHeader("Accept", value: MimeType.any.rawValue)
    }

    /// Initializer
    /// - parameter string: The URL string to use as the basis for the request
    public init?(string: String) {
        guard let components = URLComponents(string: string) else {
            return nil
        }
        self.components = components
        _ = addHeader(HttpHeader.accept(.any))
    }

    /// Initializer
    /// - parameter url: The URL to use as the basis for the request
    public init?(url: URL) {
        guard !url.isFileURL, let components = URLComponents(string: url.absoluteString) else {
            return nil
        }
        self.components = components
        _ = addHeader(HttpHeader.accept(.any))
    }

    /// Initializer
    /// - parameter baseURL: The URL to use as the basis for the request
    /// - parameter path: The path as plain text, appended as by ``appendPath(_:)``. It can't contain a query
    public init?(baseURL: URL, path: String) {
        guard !baseURL.isFileURL, let components = URLComponents(string: baseURL.absoluteString) else {
            return nil
        }
        self.components = components
        _ = appendPath(path)
        _ = addHeader(HttpHeader.accept(.any))
    }

    /// Build Request
    ///
    /// A body is sent with `POST`, `PUT`, `PATCH` and `DELETE`. With another method, `build()` leaves out
    /// the body, and `Content-Length` and `Content-Type` with it.
    /// - returns: The Newly URL Requests
    public func build() -> URLRequest? {
        var components = components
        if let pendingQueryItems {
            components.percentEncodedQueryItems = pendingQueryItems
        }
        guard let url = components.url else {
            return nil
        }

        var request = URLRequest(url: url)
        request.networkServiceType = serviceType
        request.cachePolicy = cachePolicy
        request.httpMethod = method.rawValue
        // A body that the method can't carry is left out, and so are the headers that describe it:
        // a server would wait for the announced bytes.
        let dropsBody = body != nil && !method.carriesBody
        for (key, value) in headers where !(dropsBody && ["content-length", "content-type"].contains(key.lowercased())) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if method.carriesBody {
            request.httpBody = body
        }

        return request
    }
}

// MARK: - URL
public extension URLRequestBuilder {

    /// Set the network service type
    /// - parameter type: The network service type
    /// - returns: `self`
    func setServiceType(_ type: URLRequest.NetworkServiceType) -> Self {
        serviceType = type
        return self
    }

    /// Set the cache policy
    /// - parameter policy: The cache policy. A builder uses `useProtocolCachePolicy` by default
    /// - returns: `self`
    func setCachePolicy(_ policy: URLRequest.CachePolicy) -> Self {
        cachePolicy = policy
        return self
    }

    /// Set the host
    /// - parameter host: The host
    /// - returns: `self`
    func setHost(_ host: String) -> Self {
        guard !host.isEmpty else {
            return self
        }
        components.host = host
        return self
    }

    /// Set port
    /// - parameter port: The port
    /// - returns: `self`
    func setPort(_ port: UInt) -> Self {
        components.port = Int(port)
        return self
    }

    /// Set the path
    ///
    /// The path replaces the one of the builder and starts with one `/`.
    /// - parameter path: The path as plain text, which the builder percent-encodes. It can't contain a query:
    ///   `?` is sent as `%3F`. Use ``addQueryParam(name:value:)`` for the query.
    /// - returns: `self`
    func setPath(_ path: String) -> Self {
        guard !path.isEmpty else {
            return self
        }
        join(path, to: "")
        return self
    }

    /// Append to the path
    ///
    /// One `/` separates the path of the builder and `path`, whether either of them has it or not.
    /// Escapes that the URL already has, such as `%2F`, stay as they are.
    /// - parameter path: The path as plain text, which the builder percent-encodes. It can't contain a query:
    ///   `?` is sent as `%3F`. Use ``addQueryParam(name:value:)`` for the query.
    /// - returns: `self`
    func appendPath(_ path: String) -> Self {
        guard !path.isEmpty else {
            return self
        }
        join(path, to: components.percentEncodedPath)
        return self
    }
}

private extension URLRequestBuilder {

    /// Joins `path`, which is plain text, to an encoded path. Reading `components.path` instead would
    /// decode the escapes of `base`, and `%2F` would become a separator.
    func join(_ path: String, to base: String) {
        var argument = URLComponents()
        argument.path = "/" + path.replacingOccurrences(of: "//", with: "/").drop { $0 == "/" }
        var base = base[...]
        while base.hasSuffix("/") {
            base = base.dropLast()
        }
        components.percentEncodedPath = base + argument.percentEncodedPath
    }
}

// MARK: - Fragment
public extension URLRequestBuilder {

    /// Set the fragment
    /// - parameter fragment: The fragment
    /// - returns: `self`
    func setFragment(_ fragment: String) -> Self {
        guard !fragment.isEmpty else {
            return self
        }
        components.fragment = fragment
        return self
    }
}

// MARK: - URLRequestConvertible
extension URLRequestBuilder: URLRequestConvertible {
    /// Returns the result of ``build()``. Both arguments are ignored, so set the host on the builder.
    ///
    /// - throws: `ApiError.requestEncodingFailed` when the components do not form a URL.
    public func buildRequest(baseUrl _: URL?, encoder _: JSONEncoder) throws -> URLRequest {
        guard let result = build() else {
            throw ApiError.requestEncodingFailed
        }
        return result
    }
}
