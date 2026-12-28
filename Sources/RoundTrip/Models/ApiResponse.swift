import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Represents an HTTP response including status code, headers, and body data.
/// Provides convenience methods for checking common status codes and accessing response metadata.
///
/// Example:
/// ```swift
/// let response = ApiResponse(data: responseData, response: urlResponse)
/// if response.is200 {
///     let value: MyType? = response.payloadAs(MyType.self)
/// }
/// ```
public struct ApiResponse: Sendable {

    /// The Binary Data from the `URLSessionDataTask`
    public let data: Data?

    /// Return the `statusCode` if the response is an`HTTPURLResponse`. Otherwise 0
    public let statusCode: Int

    /// The File URL Data from the `URLSessionDownloadTask`
    public let file: URL?

    /// the mime type
    public private(set) var mimeType: String?

    /// The response http headers, as `URLSession` spells their names. Use ``header(_:)`` to read one in any
    /// case: Foundation stores `ETag` as `Etag` on Apple platforms, and HTTP/2 sends lowercase names.
    public private(set) var headers: [String: any Sendable] = [:]

    /// Initializer with data and url response
    public init(data: Data?, response: URLResponse?) {
        self.data = data
        file = nil
        mimeType = response?.mimeType

        if let response = response as? HTTPURLResponse {

            for (key, value) in response.allHeaderFields {
                if let key = key as? String, let value = value as? String {
                    headers[key] = value
                }

                if let key = key as? String, let value = value as? Int {
                    headers[key] = value
                }

                if let key = key as? String, let value = value as? Date {
                    headers[key] = value
                }
            }

            statusCode = response.statusCode
        } else {
            statusCode = 0
        }
    }

    /// Initializer with data and url response
    public init(file: URL?, response: URLResponse?) {
        data = nil
        self.file = file
        mimeType = response?.mimeType

        if let response = response as? HTTPURLResponse {

            for (key, value) in response.allHeaderFields {
                if let key = key as? String, let value = value as? String {
                    headers[key] = value
                }

                if let key = key as? String, let value = value as? Int {
                    headers[key] = value
                }

                if let key = key as? String, let value = value as? Date {
                    headers[key] = value
                }
            }

            statusCode = response.statusCode
        } else {
            statusCode = 0
        }
    }

    /// Initializer for tests, and other mocking
    public init(status: UInt, data: Data? = nil, mimeType: String? = nil, headers: [String: any Sendable] = [:]) {
        self.data = data
        statusCode = Int(status)
        self.mimeType = mimeType
        self.headers = headers
        file = nil
    }

    /// Returns the value of a header, whatever the case of its name.
    ///
    /// - parameter name: The name of the header, such as `ETag`.
    /// - returns: The value as text, or `nil` when ``headers`` has no such header.
    public func header(_ name: String) -> String? {
        guard let value = headers.first(where: { $0.key.lowercased() == name.lowercased() })?.value else {
            return nil
        }
        return (value as? Date).map(DateFormatter.httpHeaderFormatter.string(from:)) ?? "\(value)"
    }

    /// Return true if the `statusCode` is `200 OK`
    public var is200: Bool {
        statusCode == 200
    }

    /// Return true if the `statusCode` is `201 Created`
    public var is201: Bool {
        statusCode == 201
    }

    /// Return true if the `statusCode` is between 200 and 299 inclusively
    public var is20x: Bool {
        (200 ..< 300).contains(statusCode)
    }

    /// Return true if the `statusCode` is `304 Not Modified`
    public var is304: Bool {
        statusCode == 304
    }

    /// Return true if the `statusCode` is `400 Bad Request`
    public var is400: Bool {
        statusCode == 400
    }

    /// Return true if the `statusCode` is `401 Unauthenticated`
    public var is401: Bool {
        statusCode == 401
    }

    /// Return true if the `statusCode` is `403 Forbidden`
    public var is403: Bool {
        statusCode == 403
    }

    /// Return true if the `statusCode` is `404 Not Found`
    public var is404: Bool {
        statusCode == 404
    }

    /// Return true if the `statusCode` is between 500 and 599 inclusively
    public var is50x: Bool {
        (500 ..< 600).contains(statusCode)
    }

    /// Decodes ``data`` as JSON, with ISO 8601 dates and Base64 data.
    ///
    /// - returns: The value, or `nil` when there is no data or it cannot be decoded. The decoding
    ///   error is logged and not returned. The status code is not checked.
    public func payloadAs<T: Decodable>(_: T.Type) -> T? {
        guard let data else {
            return nil
        }
        do {
            return try RoundTripSupport.makeJSONDecoder().decode(T.self, from: data)
        } catch {
            RoundTripSupport.log(error)
            return nil
        }
    }

    /// Checks that ``statusCode`` is one of the accepted codes.
    ///
    /// - parameter validStatusCode: The accepted codes.
    /// - throws: `ApiError.invalidStatusCode` with the status code and this response.
    public func checkForStatusCodeValidity(validStatusCode: [Int]) throws {
        if !validStatusCode.contains(statusCode) {
            throw ApiError.invalidStatusCode(statusCode, self)
        }
    }
}

// MARK: - Description
extension ApiResponse: CustomStringConvertible, CustomDebugStringConvertible {
    /// The status, MIME type and byte count of the body or downloaded file.
    ///
    /// The headers and the body are left out, because they can hold cookies and other secrets, and apps
    /// log errors that contain a response.
    public var description: String {
        let bytes = data.map { Int64($0.count) } ?? file.flatMap { RoundTripSupport.fileSize(at: $0) } ?? 0
        return "ApiResponse(status: \(statusCode), mimeType: \(mimeType ?? "nil"), bytes: \(bytes))"
    }

    /// The same text as ``description``.
    public var debugDescription: String {
        description
    }
}
