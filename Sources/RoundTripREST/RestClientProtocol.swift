#if canImport(Combine)
    import Combine
#endif
import Foundation
import RoundTrip

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Protocol defining a REST client capable of executing HTTP requests and handling responses.
/// Supports standard REST operations, file uploads, and paginated results.
///
/// RestClientProtocol provides a high-level interface for making HTTP requests with built-in support for:
/// - JSON encoding/decoding
/// - File uploads
/// - Multipart form data
/// - Pagination
/// - Authentication
///
/// Example:
/// ```swift
/// let client = RestClient(
///     baseURLProvider: baseURL,
///     apiKeyProvider: apiKey,
///     service: NetworkService(),
///     headerProvider: nil,
///     errorSubject: PassthroughSubject<ApiError, Never>()
/// )
/// let response: ApiResponse = try await client.execute(request: myRequest)
/// ```
public protocol RestClientProtocol: Sendable {
    /// Network service handling the underlying HTTP operations
    var networkService: any NetworkServiceProtocol { get }

    /// Return the base url of the rest client
    var baseURLProvider: any BaseURLProvider { get }

    /// The Api Key
    var apiKeyProvider: any ApiKeyProvider? { get }

    /// Returns the current API key from the configured provider, if available.
    func apiKey() async -> String?

    /// Returns the current API key, or throws when none is available.
    func requireApiKey() async throws -> String

    /// The default http header provider
    var headerProvider: any DefaultHttpHeaderProvider? { get }

    /// The Default JSON Decoder for responses
    var decoder: JSONDecoder { get }

    /// The Default JSON Encoder for request body
    var encoder: JSONEncoder { get }

    #if canImport(Combine)
        /// Create a web-socket
        ///
        /// The request must hold the full URL and every header: the client's base URL, default headers
        /// and access-token refresh do not apply. The recommended ``webSocket(request:)`` applies them.
        @available(*, deprecated, message: "Use webSocket(request:), which returns a WebSocketConnection.")
        @MainActor func webSocketClient(
            request: any URLRequestConvertible,
            keepAlive: WSSClient.KeepAliveConfig?
        ) throws -> WSSClient
    #endif

    /// Creates a URLRequest from a URLRequestConvertible type
    /// - Parameter convertible: The request specification
    /// - Returns: A configured URLRequest with base URL and headers applied
    /// - Throws: ApiError if request creation fails
    func createRequest(_ convertible: any URLRequestConvertible) throws -> URLRequest

    /// Executes a request and decodes the response to the specified type
    /// - Parameters:
    ///   - request: The request to execute
    ///   - validStatusCode: HTTP status codes considered valid for this request
    /// - Returns: Operation result containing the decoded response and metadata
    /// - Throws: ApiError if request fails or response cannot be decoded
    func execute<ResponseType: Decodable>(
        request: some URLRequestConvertible,
        validStatusCode: [Int]
    ) async throws -> ApiOperationResult<ResponseType>

    /// Executes a request without decoding the response
    /// - Parameters:
    ///   - request: The request to execute
    ///   - validStatusCode: HTTP status codes considered valid for this request
    /// - Returns: Raw API response with status code and data
    /// - Throws: ApiError if request fails
    func execute(
        request: some URLRequestConvertible,
        validStatusCode: [Int]
    ) async throws -> ApiResponse

    /// Uploads a file and decodes the response
    ///
    /// A `GET` request is sent as `POST`. The upload times out after the `timeoutInterval` of the
    /// request, or after one hour when that has its default of 60 seconds.
    /// - Parameters:
    ///   - request: The request containing upload details
    ///   - fileUrl: Local URL of file to upload
    ///   - progress: Optional progress tracking
    ///   - validStatusCode: HTTP status codes considered valid for this request
    /// - Returns: Operation result containing the decoded response and metadata
    /// - Throws: ApiError if upload fails or response cannot be decoded
    func upload<ResponseType: Decodable>(
        request: some URLRequestConvertible,
        fileUrl: URL,
        progress: Progress?,
        validStatusCode: [Int]
    ) async throws -> ApiOperationResult<ResponseType>

    /// Uploads a file without decoding the response
    ///
    /// A `GET` request is sent as `POST`. The upload times out after the `timeoutInterval` of the
    /// request, or after one hour when that has its default of 60 seconds.
    /// - Parameters:
    ///   - request: The request containing upload details
    ///   - fileUrl: Local URL of file to upload
    ///   - progress: Optional progress tracking
    ///   - validStatusCode: HTTP status codes considered valid for this request
    /// - Returns: Raw API response with status code and data
    /// - Throws: ApiError if upload fails
    func upload(
        request: some URLRequestConvertible,
        fileUrl: URL,
        progress: Progress?,
        validStatusCode: [Int]
    ) async throws -> ApiResponse

    /// Executes a multipart form request and decodes the response
    ///
    /// The method and `Accept` header of the request are kept. A request that sets neither is sent
    /// as `POST` and accepts `application/json`. The upload times out after the `timeoutInterval` of
    /// the request, or after one hour when that has its default of 60 seconds.
    /// - Parameters:
    ///   - request: The multipart request specification
    ///   - progress: Optional progress tracking
    ///   - validStatusCode: HTTP status codes considered valid for this request
    /// - Returns: Operation result containing the decoded response and metadata
    /// - Throws: ApiError if request fails or response cannot be decoded
    func postMultipart<ResponseType: Decodable>(
        request: some URLRequestConvertible & MultipartBodyConvertible,
        progress: Progress?,
        validStatusCode: [Int]
    ) async throws -> ApiOperationResult<ResponseType>

    /// Executes a multipart form request without decoding the response
    ///
    /// The method and `Accept` header of the request are kept. A request that sets neither is sent
    /// as `POST` and accepts `application/json`. The upload times out after the `timeoutInterval` of
    /// the request, or after one hour when that has its default of 60 seconds.
    /// - Parameters:
    ///   - request: The multipart request specification
    ///   - progress: Optional progress tracking
    ///   - validStatusCode: HTTP status codes considered valid for this request
    /// - Returns: Raw API response with status code and data
    /// - Throws: ApiError if request fails
    func postMultipart(
        request: some URLRequestConvertible & MultipartBodyConvertible,
        progress: Progress?,
        validStatusCode: [Int]
    ) async throws -> ApiResponse

    /// Opens a server-sent events stream
    ///
    /// The request is sent with an `Accept: text/event-stream` header. The method returns once
    /// a successful response starts to arrive; iterate the result to receive events.
    /// - Parameters:
    ///   - request: The request specification
    ///   - validStatusCode: HTTP status codes considered valid for this request
    /// - Returns: The events of the response body
    /// - Throws: ApiError if the request fails or the response is not a valid event stream
    func serverSentEvents(
        request: some URLRequestConvertible,
        validStatusCode: [Int]
    ) async throws -> ServerSentEvents

    /// Opens a WebSocket connection
    ///
    /// The method returns once the server accepts the WebSocket handshake. Send messages on the
    /// result, and iterate it to receive them.
    /// - Parameter request: The request specification
    /// - Returns: The open connection
    /// - Throws: ApiError if the request fails or the server rejects the handshake
    func webSocket(request: some URLRequestConvertible) async throws -> WebSocketConnection
}

public extension RestClientProtocol {
    /// Opens a server-sent events stream through ``networkService``.
    ///
    /// The request gets the base URL and default headers from ``createRequest(_:)`` and an
    /// `Accept: text/event-stream` header.
    func serverSentEvents(
        request: some URLRequestConvertible,
        validStatusCode: [Int]
    ) async throws -> ServerSentEvents {
        try await networkService.serverSentEvents(
            request: createRequest(request).acceptingServerSentEvents(),
            validStatusCode: validStatusCode
        )
    }
}

public extension RestClientProtocol {
    /// Uploads a file through ``networkService`` without decoding the response.
    ///
    /// The request gets the base URL and default headers from ``createRequest(_:)``. A `GET` request
    /// is sent as `POST`, and the upload has one hour unless the request changes its `timeoutInterval`.
    func upload(
        request: some URLRequestConvertible,
        fileUrl: URL,
        progress: Progress?,
        validStatusCode: [Int]
    ) async throws -> ApiResponse {
        let response = try await networkService.upload(createRequest(request), fileUrl: fileUrl, progress: progress)
        try response.checkForStatusCodeValidity(validStatusCode: validStatusCode)
        return response
    }
}

public extension RestClientProtocol {
    /// Opens a WebSocket connection through ``networkService``.
    ///
    /// The request gets the base URL and default headers from ``createRequest(_:)``.
    func webSocket(request: some URLRequestConvertible) async throws -> WebSocketConnection {
        try await networkService.webSocket(request: createRequest(request))
    }
}

extension NetworkServiceProtocol {
    /// Uploads a file for a REST client: as `POST` unless the request has another method that can have
    /// a body, and with the timeout of the request.
    func upload(_ request: URLRequest, fileUrl: URL, progress: Progress?) async throws -> ApiResponse {
        var request = request
        request.postUnlessMethodIsSet()
        return try await upload(request: request, fileUrl: fileUrl, timeout: request.uploadTimeout, progress: progress)
    }
}

extension URLRequest {
    func acceptingServerSentEvents() -> URLRequest {
        var request = self
        request.setValue(ServerSentEvents.mimeType, forHTTPHeaderField: "Accept")
        return request
    }
}
