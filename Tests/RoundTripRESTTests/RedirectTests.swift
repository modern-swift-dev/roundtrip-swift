// watchOS restricts listening sockets, so the loopback tests run on the other platforms.
#if !os(watchOS)
    import Foundation
    import LoopbackTestSupport
    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif
    import RoundTrip
    import RoundTripREST
    import Synchronization
    import Testing

    /// Follows redirects between two loopback servers. Another port is another origin.
    @Suite(.serialized, .timeLimit(.minutes(1))) struct RedirectTests {

        /// The headers of a request that identify the app or its user.
        private static let credentials = [
            "Authorization": "Bearer token",
            "Cookie": "session=1",
            "X-Api-Key": "key"
        ]

        /// The headers of a request that describe its content.
        private static let content = [
            "Accept": "application/json",
            "Accept-Language": "fr",
            "Content-Type": "text/plain"
        ]

        /// A send path of the library.
        enum Client: CaseIterable, Sendable {
            case networkService
            case httpClient
            case eventStream

            func send(_ request: URLRequest) async throws {
                switch self {
                    case .networkService:
                        let service = NetworkService(configuration: .ephemeral)
                        #expect(try await service.execute(request: request).data == Data("data: done\n\n".utf8))
                    case .httpClient:
                        let client = HttpClient(configuration: .ephemeral)
                        #expect(try await client.execute(request: request).data == Data("data: done\n\n".utf8))
                    case .eventStream:
                        // Releasing the service invalidates its session, which closes the stream on Apple platforms.
                        let service = NetworkService(configuration: .ephemeral)
                        defer { withExtendedLifetime(service) {} }
                        for try await event in try await service.serverSentEvents(request: request, validStatusCode: [200]) {
                            #expect(event.data == "done")
                        }
                }
            }
        }

        @Test(arguments: Client.allCases)
        func `drops credentials when a redirect leaves the origin`(client: Client) async throws {
            let other = try Recorder { _, connection in
                try connection.finish()
            }
            defer { other.server.stop() }
            let first = try Recorder { _, connection in
                try connection.redirect(to: other.server.url("/target"))
            }
            defer { first.server.stop() }

            try await client.send(Self.request(first.server.url("/start")))

            let sent = try #require(first.requests.first)
            #expect(sent.header("X-Api-Key") == "key")
            #expect(sent.header("Cookie") == "session=1")
            let redirected = try #require(other.requests.first)
            for name in Self.credentials.keys {
                #expect(redirected.header(name) == nil, "\(name)")
            }
            #expect(redirected.header("Accept") != nil)
            #expect(redirected.header("Accept-Language") == "fr")
        }

        @Test(arguments: Client.allCases)
        func `keeps headers when a redirect stays on the origin`(client: Client) async throws {
            let recorder = try Recorder { request, connection in
                if request.path == "/start" {
                    try connection.respond(status: 302, headers: ["Location": "/target"])
                } else {
                    try connection.finish()
                }
            }
            defer { recorder.server.stop() }

            try await client.send(Self.request(recorder.server.url("/start")))

            let redirected = try #require(recorder.requests.last)
            #expect(redirected.path == "/target")
            #expect(redirected.header("X-Api-Key") == "key")
            #expect(redirected.header("Cookie") == "session=1")
        }

        @Test(arguments: Client.allCases)
        func `keeps credentials dropped when redirects return to the origin`(client: Client) async throws {
            let home = Mutex<URL?>(nil)
            let other = try Recorder { request, connection in
                if request.path == "/away" {
                    try connection.respond(status: 302, headers: ["Location": "/further"])
                } else {
                    try connection.redirect(to: #require(home.withLock { $0 }))
                }
            }
            defer { other.server.stop() }
            let first = try Recorder { request, connection in
                switch request.path {
                    case "/start": try connection.redirect(to: other.server.url("/away"))
                    case "/home": try connection.respond(status: 302, headers: ["Location": "/end"])
                    default: try connection.finish()
                }
            }
            defer { first.server.stop() }
            home.withLock { $0 = first.server.url("/home") }

            try await client.send(Self.request(first.server.url("/start")))

            #expect(other.requests.map(\.path) == ["/away", "/further"])
            #expect(first.requests.map(\.path) == ["/start", "/home", "/end"])
            for request in other.requests + first.requests.dropFirst() {
                for name in Self.credentials.keys {
                    #expect(request.header(name) == nil, "\(name) on \(request.path)")
                }
            }
        }

        @Test func `keeps the method and body of a temporary redirect to another origin`() async throws {
            let other = try Recorder { _, connection in
                try connection.finish()
            }
            defer { other.server.stop() }
            let first = try Recorder { _, connection in
                try connection.redirect(to: other.server.url("/target"), status: 307)
            }
            defer { first.server.stop() }
            var request = Self.request(first.server.url("/start"))
            request.httpMethod = "POST"
            request.httpBody = Data("body".utf8)

            try await Client.networkService.send(request)

            let redirected = try #require(other.requests.first)
            #expect(redirected.method == "POST")
            #if canImport(FoundationNetworking)
                withKnownIssue("swift-corelibs-foundation loses the body of a redirected request") {
                    #expect(redirected.body == Data("body".utf8))
                }
            #else
                #expect(redirected.body == Data("body".utf8))
            #endif
            #expect(redirected.header("Content-Type") == "text/plain")
            #expect(redirected.header("X-Api-Key") == nil)
        }

        @Test func `never sends web socket credentials to another origin`() async throws {
            let other = try Recorder { request, connection in
                try connection.acceptWebSocket(request)
            }
            defer { other.server.stop() }
            let first = try Recorder { _, connection in
                try connection.redirect(to: other.server.url("/target"))
            }
            defer { first.server.stop() }

            let service = NetworkService(configuration: .ephemeral)
            defer { service.invalidate() }
            let request = Self.request(first.server.url("/start", scheme: "ws"))
            #if canImport(FoundationNetworking)
                // The Linux client does not follow redirects.
                await #expect(throws: ApiError.self) {
                    _ = try await service.webSocket(request: request)
                }
                #expect(other.requests.isEmpty)
            #else
                _ = try await service.webSocket(request: request)
                #expect(other.requests.count == 1)
            #endif

            #expect(first.requests.count == 1)
            for request in other.requests {
                for name in Self.credentials.keys {
                    #expect(request.header(name) == nil, "\(name)")
                }
            }
        }

        // MARK: Support

        private static func request(_ url: URL) -> URLRequest {
            var request = URLRequest(url: url)
            for (name, value) in credentials.merging(content, uniquingKeysWith: { $1 }) {
                request.setValue(value, forHTTPHeaderField: name)
            }
            return request
        }

        /// A server that remembers its requests.
        private final class Recorder: Sendable {
            let server: LoopbackServer
            private let received: Received

            private final class Received: Sendable {
                let requests = Mutex<[LoopbackRequest]>([])
            }

            var requests: [LoopbackRequest] {
                received.requests.withLock { $0 }
            }

            init(handler: @escaping LoopbackServer.Handler) throws {
                let received = Received()
                self.received = received
                server = try LoopbackServer.start { request, connection in
                    received.requests.withLock { $0.append(request) }
                    try handler(request, connection)
                }
            }
        }
    }

    private extension LoopbackConnection {
        func redirect(to url: URL, status: Int = 302) throws {
            try respond(status: status, headers: ["Location": url.absoluteString])
        }

        /// Answers with one event, which every client can read.
        func finish() throws {
            try respond(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data("data: done\n\n".utf8))
        }
    }
#endif
