#if canImport(Combine)
    import Combine
#endif
import Foundation
import RoundTrip

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Protocol defining network operations for HTTP requests.
/// Provides a lower-level interface for executing network operations compared to RestClientProtocol.
public protocol NetworkServiceProtocol: Sendable {

    #if canImport(Combine)
        /// Publisher for received HTTP headers from responses.
        /// Useful for processing global headers sent by the backend.
        var httpHeaders: AnyPublisher<[AnyHashable: Any], Never> {
            get
        }
    #endif

    /// The underlying URLSession used for network requests
    var session: URLSession { get }

    /// Executes a basic HTTP request
    ///
    /// ``NetworkService`` refreshes a rejected `Bearer` token, except for a request with an
    /// `httpBodyStream`: it can't be sent again, so its `401` is returned at once.
    /// - Parameter request: The URLRequest to execute
    /// - Returns: API response containing status code, headers and data
    /// - Throws: ApiError if request fails
    func execute(request: URLRequest) async throws -> ApiResponse

    /// Uploads a file using a HTTP request
    /// - Parameters:
    ///   - request: The URLRequest containing upload details
    ///   - fileUrl: Local URL of file to upload
    ///   - timeout: Maximum time to wait for upload completion
    ///   - progress: Optional progress tracking. Its total grows by the size of the body in bytes
    /// - Returns: API response from the server
    /// - Throws: ApiError if upload fails, such as `fileNotFound` when the file is missing or unreadable
    func upload(
        request: URLRequest,
        fileUrl: URL,
        timeout: TimeInterval,
        progress: Progress?
    ) async throws -> ApiResponse

    /// Executes a multipart form upload request
    /// - Parameters:
    ///   - request: The URLRequest containing upload details
    ///   - body: Multipart form data to upload
    ///   - timeout: Maximum time to wait for upload completion
    ///   - progress: Optional progress tracking. Its total grows by the size of the body in bytes
    /// - Returns: API response from the server
    /// - Throws: ApiError if upload fails, such as `fileNotFound` when the file is missing or unreadable
    func multiPartUpload(
        request: URLRequest,
        body: MultipartBody,
        timeout: TimeInterval,
        progress: Progress?
    ) async throws -> ApiResponse

    /// Downloads a file from a URL
    /// - Parameters:
    ///   - url: Remote URL to download from
    ///   - directory: Local directory to save downloaded file
    ///   - progress: Optional progress tracking
    /// - Returns: Local URL where file was saved
    /// - Throws: ApiError if download fails
    func download(url: URL, in directory: URL, progress: Progress?) async throws -> URL

    /// Opens a server-sent events stream
    ///
    /// The method returns once a successful response starts to arrive. Iterate the result to receive events.
    /// A default implementation sends the request on ``session`` without access-token refresh.
    /// - Parameters:
    ///   - request: The URLRequest to send
    ///   - validStatusCode: HTTP status codes considered valid for this request
    /// - Returns: The events of the response body
    /// - Throws: `ApiError.invalidStatusCode` with the response body and headers for a status
    ///   outside `validStatusCode`, `ApiError.responseDecodingFailed` when the response is not
    ///   `text/event-stream`, `URLError(.badServerResponse)` when the response is not HTTP, or
    ///   the transfer error mapped to an `ApiError`.
    func serverSentEvents(request: URLRequest, validStatusCode: [Int]) async throws -> ServerSentEvents

    /// Opens a WebSocket connection
    ///
    /// The method returns once the server accepts the WebSocket handshake. A default
    /// implementation opens the connection on ``session`` without access-token refresh.
    /// - Parameter request: The URLRequest to send
    /// - Returns: The open connection
    /// - Throws: `ApiError.invalidStatusCode` with the response headers when the server answers
    ///   the handshake with a status other than `101`, or the transfer error mapped to an `ApiError`.
    func webSocket(request: URLRequest) async throws -> WebSocketConnection

    /// Cancels all ongoing network operations of this service, those that wait for a new access token
    /// included. Later operations run normally.
    func cancelAll()

    /// Invalidates the session and cancels ongoing operations. Later operations throw `ApiError.cancelled`.
    func invalidate()
}

public extension NetworkServiceProtocol {
    /// Opens a server-sent events stream on ``session`` without access-token refresh.
    func serverSentEvents(request: URLRequest, validStatusCode: [Int]) async throws -> ServerSentEvents {
        let (bytes, response) = try await SessionOwner(borrowing: session).serverSentEventBytes(for: request)
        return try await ServerSentEvents(
            bytes: bytes,
            response: response,
            validStatusCode: validStatusCode
        )
    }
}

public extension NetworkServiceProtocol {
    /// Opens a WebSocket connection on ``session`` without access-token refresh.
    func webSocket(request: URLRequest) async throws -> WebSocketConnection {
        try await SessionOwner(session).openWebSocket(request)
    }
}

extension SessionOwner {
    /// Opens a WebSocket connection, mapping transfer errors to `ApiError`.
    func openWebSocket(_ request: URLRequest) async throws -> WebSocketConnection {
        do {
            return try await WebSocketConnection.open(request, on: self)
        } catch {
            throw error.asApiError
        }
    }

    /// Starts a streaming request, mapping transfer errors to `ApiError`.
    func serverSentEventBytes(for request: URLRequest) async throws -> (ResponseBodyBytes, URLResponse) {
        var request = request
        // A cached response would repeat old events.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            return try await responseBodyBytes(for: request)
        } catch {
            throw error.asApiError
        }
    }
}

extension ServerSentEvents {
    /// Validates a REST stream response. A rejected status throws with the response body and headers.
    init(bytes: ResponseBodyBytes, response: URLResponse, validStatusCode: [Int]) async throws {
        try await self.init(
            bytes: bytes,
            response: response,
            isValidStatus: validStatusCode.contains,
            invalidStatusError: .statusCodeAndResponse
        )
    }
}
