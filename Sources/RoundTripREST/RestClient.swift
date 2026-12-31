#if canImport(Combine)
    import Combine
#endif
import Foundation
import RoundTrip

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Base REST client implementation with support for API keys, custom headers,
/// and standardized error handling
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
/// The client stores only immutable `Sendable` collaborators. Foundation's JSON
/// coders and Combine's subject support synchronized use from concurrent callers.
public final class RestClient: RestClientProtocol, @unchecked Sendable {

    #if canImport(Combine)
        private let errorSubject: PassthroughSubject<ApiError, Never>
    #endif

    /// The Network service for this Rest API
    public let networkService: any NetworkServiceProtocol

    /// Return the base url of the rest client
    public let baseURLProvider: any BaseURLProvider

    /// The Api Key
    public let apiKeyProvider: any ApiKeyProvider?

    /// The default http header provider
    public let headerProvider: any DefaultHttpHeaderProvider?

    /// The Default JSON Decoder for responses
    public let decoder: JSONDecoder

    /// The Default JSON Encoder for request body
    public let encoder: JSONEncoder

    #if canImport(Combine)
        /// Creates a REST client.
        /// - Parameters:
        ///   - baseURLProvider: The provider for the request base URL.
        ///   - apiKeyProvider: The provider for the API key.
        ///   - service: The network service that provides a URL session.
        ///   - headerProvider: The provider for headers added to each request.
        ///   - errorSubject: The subject that receives API errors.
        ///   - decoder: The JSON decoder for responses.
        ///   - encoder: The JSON encoder for request bodies.
        public init(
            baseURLProvider: any BaseURLProvider,
            apiKeyProvider: any ApiKeyProvider,
            service: any NetworkServiceProtocol,
            headerProvider: any DefaultHttpHeaderProvider?,
            errorSubject: PassthroughSubject<ApiError, Never>,
            decoder: JSONDecoder = RoundTripSupport.makeJSONDecoder(),
            encoder: JSONEncoder = RoundTripSupport.makeJSONEncoder()
        ) {
            self.baseURLProvider = baseURLProvider
            self.apiKeyProvider = apiKeyProvider
            self.headerProvider = headerProvider
            self.encoder = encoder
            self.decoder = decoder
            networkService = service
            self.errorSubject = errorSubject
        }
    #else
        /// Creates a REST client.
        ///
        /// Without Combine there is no error subject: API errors are only thrown.
        /// - Parameters:
        ///   - baseURLProvider: The provider for the request base URL.
        ///   - apiKeyProvider: The provider for the API key.
        ///   - service: The network service that provides a URL session.
        ///   - headerProvider: The provider for headers added to each request.
        ///   - decoder: The JSON decoder for responses.
        ///   - encoder: The JSON encoder for request bodies.
        public init(
            baseURLProvider: any BaseURLProvider,
            apiKeyProvider: any ApiKeyProvider,
            service: any NetworkServiceProtocol,
            headerProvider: any DefaultHttpHeaderProvider?,
            decoder: JSONDecoder = RoundTripSupport.makeJSONDecoder(),
            encoder: JSONEncoder = RoundTripSupport.makeJSONEncoder()
        ) {
            self.baseURLProvider = baseURLProvider
            self.apiKeyProvider = apiKeyProvider
            self.headerProvider = headerProvider
            self.encoder = encoder
            self.decoder = decoder
            networkService = service
        }
    #endif

    /// Returns the current API key from the configured provider, if available.
    public func apiKey() async -> String? {
        await apiKeyProvider?.apiKey
    }

    /// Returns the current API key, or throws when none is available.
    public func requireApiKey() async throws -> String {
        guard let apiKey = await apiKey(), !apiKey.isEmpty else {
            throw ApiError.authenticationRequired
        }
        return apiKey
    }

    #if canImport(Combine)
        /// Create a web-socket
        ///
        /// The request must hold the full URL and every header: the client's base URL, default headers
        /// and access-token refresh do not apply. The recommended ``webSocket(request:)`` applies them.
        @available(*, deprecated, message: "Use webSocket(request:), which returns a WebSocketConnection.")
        @MainActor public func webSocketClient(
            request: any URLRequestConvertible,
            keepAlive: WSSClient.KeepAliveConfig?
        ) throws -> WSSClient {
            let urlRequest = try request.buildRequest(baseUrl: nil, encoder: encoder)
            let task = if let service = networkService as? NetworkService {
                try service.webSocketTask(with: urlRequest)
            } else {
                networkService.session.webSocketTask(with: urlRequest)
            }
            return WSSClient(
                task: task,
                keepAlive: keepAlive ?? .init(enabled: true, delay: 30.0)
            )
        }
    #endif

    // MARK: - Request Conversion
    /// Create an URL request based on the specified URLRequestConvertible
    ///
    /// Default headers apply only where the request does not set its own. `Accept: */*`, which
    /// `URLRequestBuilder` adds to every request, counts as not set.
    ///
    /// A request to another origin than the base URL (its scheme, host and port) gets only the default
    /// headers that describe the content, such as `Accept`, because the others can hold a secret.
    /// `ws` and `wss` count as `http` and `https`.
    public func createRequest(_ convertible: any URLRequestConvertible) throws -> URLRequest {
        guard let baseURL = baseURLProvider.baseURL else {
            throw ApiError.invalidURL
        }

        var request = try convertible.buildRequest(baseUrl: baseURL, encoder: encoder)
        let isSameOrigin = request.hasOrigin(of: baseURL)
        for (name, value) in headerProvider?.provideDefaultHeaders() ?? [:]
            where isSameOrigin || URLRequest.isNeutralHeader(name) {
            let requestValue = request.value(forHTTPHeaderField: name)
            let isUnset = requestValue == nil
                || (name.lowercased() == "accept" && requestValue == URLRequestBuilder.MimeType.any.rawValue)
            if isUnset {
                request.addHeader(value, name: name)
            }
        }
        return request
    }

    /// Execute a request
    ///
    /// - throws: `ApiError.invalidStatusCode` with the response, `ApiError.emptyResponseBody` when the
    ///   server sends no body, `ApiError.responseDecodingFailed`, `ApiError.cancelled`, or the
    ///   transfer error as an `ApiError`. An error from request construction or from the
    ///   ``AccessTokenRefresher`` is thrown unchanged. Only `ApiError`s are sent to the error subject.
    public func execute<ResponseType: Decodable>(
        request: some URLRequestConvertible,
        validStatusCode: [Int] = [200]
    ) async throws -> ApiOperationResult<ResponseType> {
        try await decode(
            execute(
                request: request,
                validStatusCode: validStatusCode
            )
        )
    }

    /// Execute a request
    public func execute(
        request: some URLRequestConvertible,
        validStatusCode: [Int] = [200]
    ) async throws -> ApiResponse {
        do {
            let request = try createRequest(request)
            let response = try await networkService.execute(request: request)
            try validateResponse(response: response, validStatusCode: validStatusCode)
            return response
        } catch {
            publish(error)
            throw error
        }
    }

    /// Open a server-sent events stream
    ///
    /// The request gets the base URL and default headers, and an `Accept: text/event-stream`
    /// header. It runs on the network service, so ``NetworkService`` applies its server trust
    /// policy and refreshes an expired access token once on `401`. The method returns once
    /// a successful response starts to arrive; iterate the result to receive events.
    ///
    /// The client does not reconnect when the stream ends. To resume, open a new stream with
    /// the last received `ServerSentEvent.id` in a `Last-Event-ID` header.
    ///
    /// - parameter request: The request
    /// - parameter validStatusCode: HTTP status codes considered valid for this request
    /// - returns: The events of the response body
    /// - throws: `ApiError.invalidStatusCode` with the response body and headers for a status
    ///   outside `validStatusCode`, `ApiError.responseDecodingFailed` when the response is not
    ///   `text/event-stream`, or the error from request construction or the transfer.
    ///   `ApiError`s are also sent to the error subject.
    public func serverSentEvents(
        request: some URLRequestConvertible,
        validStatusCode: [Int] = [200]
    ) async throws -> ServerSentEvents {
        do {
            let request = try createRequest(request).acceptingServerSentEvents()
            return try await networkService.serverSentEvents(request: request, validStatusCode: validStatusCode)
        } catch {
            publish(error)
            throw error
        }
    }

    /// Open a WebSocket connection
    ///
    /// The request gets the base URL and default headers. It runs on the network service, so
    /// ``NetworkService`` applies its server trust policy and refreshes an expired access token
    /// once on `401`. The method returns once the server accepts the handshake. Send messages on
    /// the result, and iterate it to receive them.
    ///
    /// - parameter request: The request
    /// - returns: The open connection
    /// - throws: `ApiError.invalidStatusCode` with the response headers when the server answers
    ///   the handshake with a status other than `101`, or the error from request construction
    ///   or the transfer. `ApiError`s are also sent to the error subject.
    public func webSocket(request: some URLRequestConvertible) async throws -> WebSocketConnection {
        do {
            return try await networkService.webSocket(request: createRequest(request))
        } catch {
            publish(error)
            throw error
        }
    }

    /// Sends an `ApiError` to the error subject, where Combine is available.
    private func publish(_ error: any Error) {
        #if canImport(Combine)
            if let error = error as? ApiError {
                errorSubject.send(error)
            }
        #endif
    }

    /// Decodes a response body, sending a failure to the error subject.
    private func decode<ResponseType: Decodable>(_ response: ApiResponse) throws -> ApiOperationResult<ResponseType> {
        do {
            guard let data = response.data, !data.isEmpty else {
                throw ApiError.emptyResponseBody
            }
            do {
                return try ApiOperationResult(response: response, value: decoder.decode(ResponseType.self, from: data))
            } catch {
                throw ApiError.responseDecodingFailed(data, error)
            }
        } catch {
            publish(error)
            throw error
        }
    }

    /// Validate Response
    private func validateResponse(response: ApiResponse, validStatusCode: [Int]) throws {
        try response.checkForStatusCodeValidity(validStatusCode: validStatusCode)
    }

    /// Upload a file
    ///
    /// The method of the request is kept, but `GET`, which every new request has, is sent as `POST`.
    /// The upload times out after the `timeoutInterval` of the request, or after one hour when that
    /// has its default of 60 seconds.
    public func upload<ResponseType: Decodable>(
        request: some URLRequestConvertible,
        fileUrl: URL,
        progress: Progress? = nil,
        validStatusCode: [Int] = [200, 201]
    ) async throws -> ApiOperationResult<ResponseType> {
        try await decode(
            upload(
                request: request,
                fileUrl: fileUrl,
                progress: progress,
                validStatusCode: validStatusCode
            )
        )
    }

    /// Upload a file without decoding the response
    ///
    /// The method of the request is kept, but `GET`, which every new request has, is sent as `POST`.
    /// The upload times out after the `timeoutInterval` of the request, or after one hour when that
    /// has its default of 60 seconds.
    public func upload(
        request: some URLRequestConvertible,
        fileUrl: URL,
        progress: Progress? = nil,
        validStatusCode: [Int] = [200, 201]
    ) async throws -> ApiResponse {
        do {
            let response = try await networkService.upload(createRequest(request), fileUrl: fileUrl, progress: progress)
            try validateResponse(response: response, validStatusCode: validStatusCode)
            return response
        } catch {
            publish(error)
            throw error
        }
    }

    /// Send a multipart request
    ///
    /// The method and `Accept` header of the request are kept. A request that sets neither is sent
    /// as `POST` and accepts `application/json`. The upload times out after the `timeoutInterval` of
    /// the request, or after one hour when that has its default of 60 seconds.
    public func postMultipart<ResponseType: Decodable>(
        request: some URLRequestConvertible & MultipartBodyConvertible,
        progress: Progress? = nil,
        validStatusCode: [Int] = [200, 201]
    ) async throws -> ApiOperationResult<ResponseType> {
        try await decode(
            postMultipart(
                request: request,
                progress: progress,
                validStatusCode: validStatusCode
            )
        )
    }

    /// Send a multipart request without decoding the response
    ///
    /// The method and `Accept` header of the request are kept. A request that sets neither is sent
    /// as `POST` and accepts `application/json`. The upload times out after the `timeoutInterval` of
    /// the request, or after one hour when that has its default of 60 seconds.
    public func postMultipart(
        request: some URLRequestConvertible & MultipartBodyConvertible,
        progress: Progress? = nil,
        validStatusCode: [Int] = [200, 201]
    ) async throws -> ApiResponse {
        do {
            let body = try request.multiPartBody(encoder: encoder)
            defer {
                body.cleanup()
            }
            var request = try createRequest(request)
            request.multipartHeaders(for: body)

            let response = try await networkService.multiPartUpload(
                request: request,
                body: body,
                timeout: request.uploadTimeout,
                progress: progress
            )

            try validateResponse(response: response, validStatusCode: validStatusCode)

            return response
        } catch {
            publish(error)
            throw error
        }
    }

}
