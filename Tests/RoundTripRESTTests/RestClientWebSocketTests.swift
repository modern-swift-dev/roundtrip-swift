// watchOS restricts Network.framework listeners, so these loopback tests run on the other platforms.
#if canImport(Combine) && canImport(Network) && !os(watchOS)
    import Combine
    import CryptoKit
    import Foundation
    import Network
    import RoundTrip
    @testable import RoundTripREST
    import Synchronization
    import Testing

    @Suite(.serialized, .timeLimit(.minutes(1))) struct RestClientWebSocketTests {

        @Test func opensThroughBaseURLWithDefaultHeaders() async throws {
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

        @Test func refreshesExpiredTokenOnceAndRetries() async throws {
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

        @Test func surfacesSecondUnauthorizedWithoutRetrying() async throws {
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

        @Test func unauthorizedWithoutBearerTokenDoesNotRefresh() async throws {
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

        @Test func rejectedHandshakePreservesHeadersAndPublishesError() async throws {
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

            do {
                _ = try await client(baseURL: server.baseURL, service: service, errorSubject: subject)
                    .webSocket(request: SocketRequest())
                Issue.record("Opening the socket should have thrown")
            } catch {
                assertForbidden(error)
            }

            #expect(published.count == 1)
            if let error = published.first {
                assertForbidden(error)
            }
        }

        @Test func customNetworkServiceOpensThroughDefaultImplementation() async throws {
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
        let httpHeaders = Empty<[AnyHashable: Any], Never>().eraseToAnyPublisher()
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
    /// receives one ``greeting`` text message, then the server ignores it. A rejected one gets
    /// a plain HTTP status.
    ///
    /// Thread Safety: Network.framework callbacks run on a private serial queue, and the mutable
    /// state is protected by a mutex.
    private final class HandshakeServer: @unchecked Sendable {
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

        private struct State {
            var requests: [Request] = []
            var connections: [NWConnection] = []
            var port: UInt16 = 0
        }

        private let listener: NWListener
        private let queue = DispatchQueue(label: "websocket-handshake-server")
        private let state = Mutex(State())
        private let handler: @Sendable (Request) -> Reply

        /// The server address with an `/api` path, as a REST base URL.
        var baseURL: URL {
            let port = state.withLock { $0.port }
            // swiftlint:disable:next force_unwrapping
            return URL(string: "http://127.0.0.1:\(port)/api")!
        }

        var requests: [Request] {
            state.withLock { $0.requests }
        }

        static func start(handler: @escaping @Sendable (Request) -> Reply) async throws -> HandshakeServer {
            let server = try HandshakeServer(handler: handler)
            try await server.listen()
            return server
        }

        private init(handler: @escaping @Sendable (Request) -> Reply) throws {
            self.handler = handler
            listener = try NWListener(using: .tcp, on: .any)
        }

        private func listen() async throws {
            let (ready, readyContinuation) = AsyncThrowingStream<UInt16, any Error>.makeStream()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                    case .ready:
                        readyContinuation.yield(listener.port?.rawValue ?? 0)
                        readyContinuation.finish()
                    case let .failed(error):
                        readyContinuation.finish(throwing: error)
                    default:
                        break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.start(queue: queue)

            for try await port in ready {
                state.withLock { $0.port = port }
            }
        }

        func stop() {
            listener.cancel()
            let connections = state.withLock { $0.connections }
            connections.forEach { $0.cancel() }
        }

        private func accept(_ connection: NWConnection) {
            state.withLock { $0.connections.append(connection) }
            connection.start(queue: queue)
            readHead(on: connection, buffer: Data())
        }

        /// Reads until the end of the request headers, then answers.
        private func readHead(on connection: NWConnection, buffer: Data) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] content, _, isComplete, error in
                guard let self, error == nil else {
                    return
                }
                let buffer = buffer + (content ?? Data())
                guard let head = String(bytes: buffer, encoding: .utf8), head.contains("\r\n\r\n") else {
                    if !isComplete {
                        readHead(on: connection, buffer: buffer)
                    }
                    return
                }
                answer(Self.parse(head), on: connection)
            }
        }

        private func answer(_ request: Request, on connection: NWConnection) {
            state.withLock { $0.requests.append(request) }

            switch handler(request) {
                case .accept:
                    let key = request.headers["sec-websocket-key"] ?? ""
                    // RFC 6455 section 4.2.2: hash the key with the protocol GUID.
                    let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
                    let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                        + "Sec-WebSocket-Accept: \(Data(digest).base64EncodedString())\r\n\r\n"
                    // An unmasked final text frame whose payload is shorter than 126 bytes.
                    let payload = Data(Self.greeting.utf8)
                    let frame = Data([0x81, UInt8(payload.count)]) + payload
                    connection.send(content: Data(head.utf8) + frame, completion: .idempotent)
                case let .reject(status, headers):
                    let fields = headers.map { "\($0.key): \($0.value)\r\n" }.joined()
                    let head = "HTTP/1.1 \(status) Rejected\r\n\(fields)Content-Length: 0\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in
                        connection.cancel()
                    })
            }
        }

        private static func parse(_ head: String) -> Request {
            let lines = head.components(separatedBy: "\r\n")
            let path = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let separator = line.firstIndex(of: ":") else {
                    continue
                }
                let name = line[..<separator].lowercased()
                headers[name] = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            }
            return Request(path: path, headers: headers)
        }
    }

#endif
