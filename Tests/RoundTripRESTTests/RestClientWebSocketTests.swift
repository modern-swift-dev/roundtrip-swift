// watchOS restricts listening sockets, so these loopback tests run on the other platforms.
#if !os(watchOS)
    #if canImport(Combine)
        import Combine
    #endif
    import Foundation
    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif
    import LoopbackTestSupport
    import RoundTrip
    @testable import RoundTripREST
    import Synchronization
    import Testing

    @Suite(.serialized, .timeLimit(.minutes(1))) struct RestClientWebSocketTests {

        @Test func `opens through base URL with default headers`() async throws {
            let server = try await HandshakeServer.start { _ in .accept }
            defer { server.stop() }
            let service = NetworkService()
            defer { service.invalidate() }

            let socket = try await client(baseURL: server.baseURL, service: service, headers: ["X-Test": "value"])
                .webSocket(request: SocketRequest())
            defer { socket.close() }

            var iterator = socket.makeAsyncIterator()
            #expect(try await iterator.next() == .text(HandshakeServer.greeting))
            let request = try #require(server.requests.first)
            #expect(request.path == "/api/socket")
            #expect(request.headers["x-test"] == "value")
        }

        @Test func `refreshes expired token once and retries`() async throws {
            let server = try await HandshakeServer.start { request in
                request.headers["authorization"] == "Bearer replacement-token" ? .accept : .reject(status: 401)
            }
            defer { server.stop() }
            let refresher = SocketRefresher()
            let service = NetworkService(accessTokenRefresher: refresher)
            defer { service.invalidate() }

            let socket = try await client(baseURL: server.baseURL, service: service)
                .webSocket(request: SocketRequest(headers: ["Authorization": "Bearer expired-token"]))
            defer { socket.close() }

            var iterator = socket.makeAsyncIterator()
            #expect(try await iterator.next() == .text(HandshakeServer.greeting))
            #expect(server.requests.map { $0.headers["authorization"] } == ["Bearer expired-token", "Bearer replacement-token"])
            #expect(await refresher.failedTokens == ["expired-token"])
        }

        @Test func `surfaces second unauthorized without retrying`() async throws {
            let server = try await HandshakeServer.start { _ in .reject(status: 401) }
            defer { server.stop() }
            let refresher = SocketRefresher()
            let service = NetworkService(accessTokenRefresher: refresher)
            defer { service.invalidate() }

            await #expect {
                _ = try await client(baseURL: server.baseURL, service: service)
                    .webSocket(request: SocketRequest(headers: ["Authorization": "Bearer expired-token"]))
            } throws: { error in
                guard case let .invalidStatusCode(code, _) = error as? ApiError else {
                    return false
                }
                return code == 401
            }

            #expect(server.requests.count == 2)
            #expect(await refresher.failedTokens == ["expired-token"])
        }

        @Test func `unauthorized without bearer token does not refresh`() async throws {
            let server = try await HandshakeServer.start { _ in .reject(status: 401) }
            defer { server.stop() }
            let refresher = SocketRefresher()
            let service = NetworkService(accessTokenRefresher: refresher)
            defer { service.invalidate() }

            await #expect(throws: ApiError.self) {
                _ = try await client(baseURL: server.baseURL, service: service).webSocket(request: SocketRequest())
            }

            #expect(server.requests.count == 1)
            #expect(await refresher.failedTokens.isEmpty)
        }

        @Test func `rejected handshake preserves headers`() async throws {
            let server = try await HandshakeServer.start { _ in
                .reject(status: 403, headers: ["X-Request-ID": "request-123"])
            }
            defer { server.stop() }
            let service = NetworkService()
            defer { service.invalidate() }

            do {
                _ = try await client(baseURL: server.baseURL, service: service).webSocket(request: SocketRequest())
                Issue.record("Opening the socket should have thrown")
            } catch {
                assertForbidden(error)
            }
        }

        #if canImport(Combine)
            @Test func `rejected handshake publishes error`() async throws {
                let server = try await HandshakeServer.start { _ in
                    .reject(status: 403, headers: ["X-Request-ID": "request-123"])
                }
                defer { server.stop() }
                let service = NetworkService()
                defer { service.invalidate() }
                let subject = PassthroughSubject<ApiError, Never>()
                var published: [ApiError] = []
                let cancellable = subject.sink { published.append($0) }
                defer { cancellable.cancel() }

                _ = try? await client(baseURL: server.baseURL, service: service, errorSubject: subject)
                    .webSocket(request: SocketRequest())

                #expect(published.count == 1)
                if let error = published.first {
                    assertForbidden(error)
                }
            }
        #endif

        @Test func `custom network service opens through default implementation`() async throws {
            let server = try await HandshakeServer.start { _ in .accept }
            defer { server.stop() }
            let service = MinimalSocketNetworkService()
            defer { service.invalidate() }

            let socket = try await client(baseURL: server.baseURL, service: service).webSocket(request: SocketRequest())
            defer { socket.close() }

            var iterator = socket.makeAsyncIterator()
            #expect(try await iterator.next() == .text(HandshakeServer.greeting))
        }

        private func assertForbidden(_ error: any Error, sourceLocation: SourceLocation = #_sourceLocation) {
            guard case let .invalidStatusCode(code, response) = error as? ApiError else {
                Issue.record("Expected invalid status code error, got \(error)", sourceLocation: sourceLocation)
                return
            }
            #expect(code == 403, sourceLocation: sourceLocation)
            #expect(response?.statusCode == 403, sourceLocation: sourceLocation)
            #expect(response?.headers["X-Request-ID"] as? String == "request-123", sourceLocation: sourceLocation)
        }

        #if canImport(Combine)
            private func client(
                baseURL: URL,
                service: any NetworkServiceProtocol,
                headers: [String: String] = [:],
                errorSubject: PassthroughSubject<ApiError, Never> = .init()
            ) -> RestClient {
                RestClient(
                    baseURLProvider: SocketBaseURLProvider(baseURL: baseURL),
                    apiKeyProvider: SocketApiKeyProvider(),
                    service: service,
                    headerProvider: SocketHeaderProvider(headers: headers),
                    errorSubject: errorSubject
                )
            }
        #else
            private func client(
                baseURL: URL,
                service: any NetworkServiceProtocol,
                headers: [String: String] = [:]
            ) -> RestClient {
                RestClient(
                    baseURLProvider: SocketBaseURLProvider(baseURL: baseURL),
                    apiKeyProvider: SocketApiKeyProvider(),
                    service: service,
                    headerProvider: SocketHeaderProvider(headers: headers)
                )
            }
        #endif
    }

    private struct SocketBaseURLProvider: BaseURLProvider { let baseURL: URL? }
    private struct SocketApiKeyProvider: ApiKeyProvider { let apiKey: String? = nil }
    private struct SocketHeaderProvider: DefaultHttpHeaderProvider {
        let headers: [String: String]
        func provideDefaultHeaders() -> [String: String] {
            headers
        }
    }

    private struct SocketRequest: URLRequestConvertible {
        var headers: [String: String] = [:]

        func buildRequest(baseUrl: URL?, encoder _: JSONEncoder) throws -> URLRequest {
            guard let baseUrl else {
                throw ApiError.invalidURL
            }
            var request = URLRequest(url: baseUrl.appendingPathComponent("socket"))
            for (name, value) in headers {
                request.setValue(value, forHTTPHeaderField: name)
            }
            return request
        }
    }

    private actor SocketRefresher: AccessTokenRefresher {
        private(set) var failedTokens: [String] = []

        func refreshAccessToken(after failedAccessToken: String, execute _: @escaping NetworkRequestExecutor) async throws -> String? {
            failedTokens.append(failedAccessToken)
            return "replacement-token"
        }
    }

    /// A conformer written before `webSocket(request:)` existed.
    /// The publisher is immutable and the session is safe to use concurrently.
    private final class MinimalSocketNetworkService: NetworkServiceProtocol, @unchecked Sendable {
        #if canImport(Combine)
            let httpHeaders = Empty<[AnyHashable: Any], Never>().eraseToAnyPublisher()
        #endif
        let session = URLSession(configuration: .ephemeral)

        func execute(request _: URLRequest) async throws -> ApiResponse {
            ApiResponse(status: 200)
        }

        func upload(request _: URLRequest, fileUrl _: URL, timeout _: TimeInterval, progress _: Progress?) async throws -> ApiResponse {
            ApiResponse(status: 200)
        }

        func multiPartUpload(request _: URLRequest, body _: MultipartBody, timeout _: TimeInterval, progress _: Progress?) async throws -> ApiResponse {
            ApiResponse(status: 200)
        }

        func download(url _: URL, in _: URL, progress _: Progress?) async throws -> URL {
            throw ApiError.invalidURL
        }

        func cancelAll() {}

        func invalidate() {
            session.invalidateAndCancel()
        }
    }

    /// A loopback server that answers WebSocket handshakes.
    ///
    /// For each handshake it asks a handler whether to accept it. An accepted connection
    /// receives one ``greeting`` text message, in the same write as the handshake response, then
    /// the server ignores it. A rejected one gets a plain HTTP status.
    ///
    /// Thread Safety: connections run on server threads, and the recorded requests are protected
    /// by a mutex.
    private final class HandshakeServer: Sendable {
        static let greeting = "hello"

        enum Reply: Sendable {
            /// Complete the handshake and send ``greeting``.
            case accept

            /// Answer with a plain HTTP status.
            case reject(status: Int, headers: [String: String] = [:])
        }

        struct Request: Sendable {
            let path: String

            /// Header values keyed by lowercased name.
            let headers: [String: String]
        }

        /// The requests the server received, shared with its connection handler.
        private final class Log: Sendable {
            let requests = Mutex<[Request]>([])
        }

        private let server: LoopbackServer
        private let log = Log()

        /// The server address with an `/api` path, as a REST base URL.
        var baseURL: URL {
            server.url("/api")
        }

        var requests: [Request] {
            log.requests.withLock { $0 }
        }

        static func start(handler: @escaping @Sendable (Request) -> Reply) async throws -> HandshakeServer {
            try HandshakeServer(handler: handler)
        }

        private init(handler: @escaping @Sendable (Request) -> Reply) throws {
            let log = log
            server = try LoopbackServer.start { loopbackRequest, connection in
                let request = Request(path: loopbackRequest.path, headers: loopbackRequest.headers)
                log.requests.withLock { $0.append(request) }
                switch handler(request) {
                    case .accept:
                        try connection.acceptWebSocket(loopbackRequest, greeting: Self.greeting)
                        connection.waitForClose()
                    case let .reject(status, headers):
                        try connection.respond(status: status, headers: headers)
                }
            }
        }

        func stop() {
            server.stop()
        }
    }

#endif
