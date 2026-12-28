import Foundation
import RoundTrip

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Extensions for URLRequest to simplify common REST operations.
/// Provides fluent interface for configuring requests.
public extension URLRequest {

    /// Initialize with URL and query parameters
    /// - Parameters:
    ///   - url: Base URL for request
    ///   - queryParams: Optional query parameters to append
    /// - Throws: URLError if URL creation fails
    init(
        url: URL,
        queryParams: [String: any FormEncodable]?
    ) throws {
        try self.init(url: URLComponents.create(url: url, queryParams: queryParams))
    }

    /// Initialize with base URL, path and query parameters
    /// - Parameters:
    ///   - baseUrl: Base URL for request
    ///   - path: Path to append to the path of the base URL, as plain text. It can't contain a query
    ///   - queryParams: Optional query parameters to append
    /// - Throws: URLError if URL creation fails
    init(
        baseUrl: URL,
        path: String,
        queryParams: [String: any FormEncodable]?
    ) throws {
        try self.init(url: URLComponents.create(baseUrl: baseUrl, path: path, queryParams: queryParams))
    }

    /// Sets an HTTP header, replacing its current value.
    /// - Parameters:
    ///   - value: Header value, or `nil` to remove the header
    ///   - name: Header name
    mutating func addHeader(_ value: String?, name: String) {
        setValue(value, forHTTPHeaderField: name)
    }

    /// Add encodable body to request
    /// - Parameters:
    ///   - value: Encodable value to use as body
    ///   - encoder: JSONEncoder to use
    /// - Returns: Self for chaining
    /// - Throws: Encoding error if body cannot be encoded
    @discardableResult mutating func codableBody(_ value: some Encodable, encoder: JSONEncoder) throws -> Self {
        httpBody = try encoder.encode(value)
        return self
    }

    /// Set method to POST
    /// - Returns: Self for chaining
    @discardableResult mutating func post() -> Self {
        httpMethod = "POST"
        return self
    }

    /// Set method to PUT
    /// - Returns: Self for chaining
    @discardableResult mutating func put() -> Self {
        httpMethod = "PUT"
        return self
    }

    /// Set method to DELETE
    /// - Returns: Self for chaining
    @discardableResult mutating func delete() -> Self {
        httpMethod = "DELETE"
        return self
    }

    /// Set method to PATCH
    /// - Returns: Self for chaining
    @discardableResult mutating func patch() -> Self {
        httpMethod = "PATCH"
        return self
    }

    /// Set method to GET
    /// - Returns: Self for chaining
    @discardableResult mutating func get() -> Self {
        httpMethod = "GET"
        return self
    }

    /// Set Accept header to application/json
    /// - Returns: Self for chaining
    @discardableResult mutating func acceptJson() -> Self {
        accept(mimeType: "application/json")
    }

    /// Set Accept header
    /// - Parameter mimeType: MIME type to accept
    /// - Returns: Self for chaining
    @discardableResult mutating func accept(mimeType: String) -> Self {
        addHeader(mimeType, name: "Accept")
        return self
    }

    /// Set Authorization header
    /// - Parameter value: Authorization value
    /// - Returns: Self for chaining
    @discardableResult mutating func authorization(_ value: String) -> Self {
        addHeader(value, name: "Authorization")
        return self
    }

    /// Set Bearer token Authorization header
    /// - Parameter value: Token value
    /// - Returns: Self for chaining
    @discardableResult mutating func bearerTokenAuthorization(_ value: String) -> Self {
        addHeader("Bearer \(value)", name: "Authorization")
        return self
    }

    /// Set Content-Type to application/json
    /// - Returns: Self for chaining
    @discardableResult mutating func contentJson() -> Self {
        contentType(mimeType: "application/json")
        return self
    }

    /// Set Content-Type header
    /// - Parameter mimeType: MIME type for content
    /// - Returns: Self for chaining
    @discardableResult mutating func contentType(mimeType: String) -> Self {
        addHeader(mimeType, name: "Content-Type")
        return self
    }

    /// Set Accept header to application/json, set method to GET and add Authorization header if provided
    /// - Parameters:
    ///   - authorizations: Optional authorization value
    ///   - isBearerToken: Whether the authorization value is a Bearer token
    /// - Returns: Self for chaining
    @discardableResult mutating func getJson(authorizations: String? = nil, isBearerToken: Bool = false) -> Self {
        get()
        acceptJson()
        if let authorizations {
            if isBearerToken {
                bearerTokenAuthorization(authorizations)
            } else {
                authorization(authorizations)
            }
        }
        return self
    }

    /// Set method to POST, set Accept header to application/json, add Authorization header if provided and set Content-Type to application/json
    /// - Parameters:
    ///   - authorizations: Optional authorization value
    ///   - body: Encodable body to use
    ///   - encoder: JSONEncoder to use
    ///   - isBearerToken: Whether the authorization value is a Bearer token
    /// - Returns: Self for chaining
    /// - Throws: Encoding error if body cannot be encoded
    @discardableResult mutating func postJson(authorizations: String? = nil, body: some Encodable, encoder: JSONEncoder, isBearerToken: Bool = false) throws -> Self {
        post()
        acceptJson()
        contentJson()
        if let authorizations {
            if isBearerToken {
                bearerTokenAuthorization(authorizations)
            } else {
                authorization(authorizations)
            }
        }
        try codableBody(body, encoder: encoder)
        return self
    }

    /// Set method to PUT, set Accept header to application/json, add Authorization header if provided and set Content-Type to application/json
    /// - Parameters:
    ///   - authorizations: Optional authorization value
    ///   - body: Encodable body to use
    ///   - encoder: JSONEncoder to use
    ///   - isBearerToken: Whether the authorization value is a Bearer token
    /// - Returns: Self for chaining
    /// - Throws: Encoding error if body cannot be encoded
    @discardableResult mutating func putJson(authorizations: String? = nil, body: some Encodable, encoder: JSONEncoder, isBearerToken: Bool = false) throws -> Self {
        put()
        acceptJson()
        contentJson()
        if let authorizations {
            if isBearerToken {
                bearerTokenAuthorization(authorizations)
            } else {
                authorization(authorizations)
            }
        }
        try codableBody(body, encoder: encoder)
        return self
    }

    /// Set method to DELETE, set Accept header to application/json and add Authorization header if provided
    /// - Parameters:
    ///   - authorizations: Optional authorization value
    ///   - isBearerToken: Whether the authorization value is a Bearer token
    /// - Returns: Self for chaining
    @discardableResult mutating func deleteJson(authorizations: String? = nil, isBearerToken: Bool = false) -> Self {
        delete()
        acceptJson()
        if let authorizations {
            if isBearerToken {
                bearerTokenAuthorization(authorizations)
            } else {
                authorization(authorizations)
            }
        }
        return self
    }

    /// Set method to POST, set Accept header to application/json, add Authorization header if provided and attach a multipart body
    ///
    /// The body stays usable after `MultipartBody.cleanup()`. For a large body, prefer
    /// `HttpClient.multiPartUpload` or `RestClient.postMultipart`, which upload from the file.
    /// - Parameters:
    ///   - authorizations: Optional authorization value
    ///   - body: MultipartBody to use
    ///   - isBearerToken: Whether the authorization value is a Bearer token
    /// - Returns: Self for chaining
    /// - Throws: The error from reading the file of the body
    @discardableResult mutating func postMultipart(authorizations: String? = nil, body: MultipartBody, isBearerToken: Bool = false) throws -> Self {
        // Mapped, so that the file is not copied into memory here.
        let data = try Data(contentsOf: body.url, options: .mappedIfSafe)
        if let authorizations {
            if isBearerToken {
                bearerTokenAuthorization(authorizations)
            } else {
                authorization(authorizations)
            }
        }
        post()
        acceptJson()
        self = body.apply(self)
        httpBody = data
        return self
    }

    /// Set the headers of a multipart request whose body is uploaded from its file, and the method
    /// and `Accept` header where the request has none of its own
    ///
    /// `GET`, the method of a new request, and `Accept: */*`, which `URLRequestBuilder` adds to
    /// every request, count as not set.
    internal mutating func multipartHeaders(for body: MultipartBody) {
        postUnlessMethodIsSet()
        let accept = value(forHTTPHeaderField: "Accept")
        if accept == nil || accept == URLRequestBuilder.MimeType.any.rawValue {
            acceptJson()
        }
        self = body.apply(self)
    }

    /// Set the method of an upload to POST where the request has none of its own. `GET`, the method
    /// of a new request, counts as not set and can't have a body.
    internal mutating func postUnlessMethodIsSet() {
        if httpMethod == nil || httpMethod == "GET" {
            post()
        }
    }

    /// The timeout of an upload: one hour, unless the request changed its `timeoutInterval` from the
    /// default of 60 seconds
    internal var uploadTimeout: TimeInterval {
        timeoutInterval == 60 ? 3600 : timeoutInterval
    }

}

/// Extensions for URLComponents to handle query parameters
public extension URLComponents {
    /// Creates URL with a path and query parameters
    ///
    /// Both are added to what the base URL already has: `/users` on `https://example.com/v1`
    /// gives `https://example.com/v1/users`.
    /// - Parameters:
    ///   - baseUrl: The base URL
    ///   - path: Path to append, with or without a leading `/`. It is plain text: it must not be percent-encoded
    ///     and can't contain a query, which `queryParams` adds
    ///   - queryParams: Optional query parameters to append
    /// - Returns: URL with query parameters
    /// - Throws: URLError if URL creation fails
    static func create(baseUrl: URL, path: String, queryParams: [String: any FormEncodable]? = nil) throws -> URL {
        try create(url: path.isEmpty ? baseUrl : baseUrl.appending(path: path), queryParams: queryParams)
    }

    /// Creates URL with query parameters
    /// - Parameters:
    ///   - url: Base URL
    ///   - queryParams: Optional query parameters to append
    /// - Returns: URL with query parameters
    /// - Throws: URLError if URL creation fails
    static func create(url: URL, queryParams: [String: any FormEncodable]? = nil) throws -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            throw URLError(.badURL)
        }

        if let queryParams, !queryParams.isEmpty {
            var existingParams = components.percentEncodedQueryItems ?? []
            existingParams.append(
                contentsOf: queryParams.sorted(by: { $0.key < $1.key })
                    .map {
                        URLQueryItem(
                            name: $0.addingPercentEncoding(withAllowedCharacters: .improvedQueryAllowed) ?? $0,
                            value: $1.formEncodableValue().addingPercentEncoding(withAllowedCharacters: .improvedQueryAllowed)
                        )
                    }
            )
            components.percentEncodedQueryItems = existingParams
        }

        guard let url = components.url else {
            throw URLError(.badURL)
        }
        return url
    }
}
