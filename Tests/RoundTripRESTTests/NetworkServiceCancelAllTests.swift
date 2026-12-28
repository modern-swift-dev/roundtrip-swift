// watchOS restricts listening sockets, so the loopback tests run on the other platforms.
#if !os(watchOS)
    import Foundation
    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif
    import LoopbackTestSupport
    import RoundTrip
    import RoundTripREST
    import Synchronization
    import Testing

    @Suite(.serialized, .timeLimit(.minutes(1))) struct NetworkServiceCancelAllTests {

        @Test(arguments: Operation.allCases)
        func `a request that waits for a refresh is cancelled and not sent again`(operation: Operation) async throws {
            let api = RefreshAPI()
            let server = try api.start()
            defer { server.stop() }
            let refresher = HeldRefresher(.returnsToken)
            let service = NetworkService(configuration: .ephemeral, accessTokenRefresher: refresher)
            let request = Task { try await operation.run(on: service, server: server) }
            await refresher.started()

            service.cancelAll()
            refresher.finish()

            await Self.expectCancelled(request)
            #expect(try await service.execute(request: Self.request(server, path: "/after", token: "new")).statusCode == 200)
            #expect(api.paths == ["/", "/after"])
        }

        @Test(arguments: Operation.allCases)
        func `a request that waits for its response is cancelled`(operation: Operation) async throws {
            let (arrivals, arrival) = AsyncStream<Void>.makeStream()
            let server = try LoopbackServer.start { _, connection in
                arrival.yield()
                connection.waitForClose()
            }
            defer { server.stop() }
            let service = NetworkService(configuration: .ephemeral)
            let request = Task { try await operation.run(on: service, server: server) }
            for await _ in arrivals {
                break
            }

            service.cancelAll()

            await Self.expectCancelled(request)
        }

        @Test func `requests started after cancelAll work normally`() async throws {
            let api = RefreshAPI()
            let server = try api.start()
            defer { server.stop() }
            let refresher = HeldRefresher(.returnsToken)
            let service = NetworkService(configuration: .ephemeral, accessTokenRefresher: refresher)
            let waiting = Task { try await service.execute(request: Self.request(server, token: "old")) }
            await refresher.started()

            for _ in 0 ..< 50 {
                service.cancelAll()
                #expect(try await service.execute(request: Self.request(server, token: "new")).statusCode == 200)
            }
            // The refresh of the cancelled request is still held. This one starts its own.
            #expect(try await service.execute(request: Self.request(server, token: "old")).statusCode == 200)

            refresher.finish()
            await Self.expectCancelled(waiting)
        }

        enum Canceller: CaseIterable, Sendable {
            /// The service whose request started the shared refresh
            case starter
            /// The service whose request joined it
            case joiner
        }

        @Test(arguments: Canceller.allCases)
        func `cancelAll keeps the refresh that another service waits for`(canceller: Canceller) async throws {
            let api = RefreshAPI()
            let server = try api.start()
            defer { server.stop() }
            let refresher = HeldRefresher(.sendsRequest(server.url("/refresh")))
            let starter = NetworkService(configuration: .ephemeral, accessTokenRefresher: refresher)
            let joiner = NetworkService(configuration: .ephemeral, accessTokenRefresher: refresher)
            let first = Task { try await starter.execute(request: Self.request(server, token: "old")) }
            await api.refreshArrived()
            let second = Task { try await joiner.execute(request: Self.request(server, path: "/second", token: "old")) }
            await api.rejected("/second")
            // The session reports its results in order, so the request joins the refresh meanwhile.
            for _ in 0 ..< 10 {
                _ = try await joiner.execute(request: Self.request(server, token: "new"))
            }

            let (cancelled, kept) = canceller == .starter ? (starter, joiner) : (joiner, starter)
            cancelled.cancelAll()
            await Self.settleCancellation(of: cancelled)
            api.answerRefresh()

            await Self.expectCancelled(canceller == .starter ? first : second)
            #expect(try await (canceller == .starter ? second : first).value.statusCode == 200)
            #expect(refresher.failedTokens == ["old"])
            withExtendedLifetime(kept) {}
        }

        @Test func `cancelAll cancels a refresh that nothing waits for`() async throws {
            let api = RefreshAPI()
            let server = try api.start()
            defer { server.stop() }
            let refresher = HeldRefresher(.sendsRequest(server.url("/refresh")))
            let service = NetworkService(configuration: .ephemeral, accessTokenRefresher: refresher)
            let request = Task { try await service.execute(request: Self.request(server, token: "old")) }
            await api.refreshArrived()

            service.cancelAll()

            await Self.expectCancelled(request)
            // The server still holds the answer.
            await refresher.failed()
            api.answerRefresh()
        }

        // MARK: Support

        /// The methods of the service that refresh a token.
        enum Operation: CaseIterable, Sendable {
            case execute
            case upload
            case multiPartUpload
            case serverSentEvents
            case webSocket

            func run(on service: NetworkService, server: LoopbackServer) async throws {
                var request = NetworkServiceCancelAllTests.request(server, token: "old")
                switch self {
                    case .execute:
                        _ = try await service.execute(request: request)
                    case .upload:
                        request.httpMethod = "POST"
                        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cancel-all-\(UUID())")
                        try Data("body".utf8).write(to: file)
                        defer { try? FileManager.default.removeItem(at: file) }
                        _ = try await service.upload(request: request, fileUrl: file, progress: nil)
                    case .multiPartUpload:
                        request.httpMethod = "POST"
                        let body = try #require(try MultipartBody.Builder()).addBinaryPart("name", data: Data("value".utf8)).build()
                        _ = try await service.multiPartUpload(request: request, body: body, progress: nil)
                    case .serverSentEvents:
                        _ = try await service.serverSentEvents(request: request, validStatusCode: [200])
                    case .webSocket:
                        request.url = server.url("/", scheme: "ws")
                        _ = try await service.webSocket(request: request)
                }
            }
        }

        private static func request(_ server: LoopbackServer, path: String = "/", token: String) -> URLRequest {
            var request = URLRequest(url: server.url(path))
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            return request
        }

        /// Returns once the session has cancelled the tasks that `cancelAll()` asked it for.
        private static func settleCancellation(of service: NetworkService) async {
            await withCheckedContinuation { continuation in
                service.session.getAllTasks { _ in continuation.resume() }
            }
        }

        private static func expectCancelled(_ request: Task<some Sendable, any Error>) async {
            let error = await #expect(throws: ApiError.self) {
                _ = try await request.value
            }
            #expect(error.isCancelled)
        }
    }

    /// Holds its first refresh until the test ends it.
    private final class HeldRefresher: AccessTokenRefresher {
        enum Behavior: Sendable {
            /// Returns the token when the test calls `finish()`, cancelled or not.
            case returnsToken
            /// Sends a request, which the server holds.
            case sendsRequest(URL)
        }

        private let behavior: Behavior
        private let tokens = Mutex<[String]>([])
        private let start = AsyncStream<Void>.makeStream()
        private let end = AsyncStream<Void>.makeStream()
        private let failure = AsyncStream<Void>.makeStream()

        init(_ behavior: Behavior) {
            self.behavior = behavior
        }

        var failedTokens: [String] {
            tokens.withLock(\.self)
        }

        func started() async {
            for await _ in start.stream {
                return
            }
        }

        func finish() {
            end.continuation.finish()
        }

        /// Waits until the request of the refresher fails.
        func failed() async {
            for await _ in failure.stream {
                return
            }
        }

        func refreshAccessToken(after failedAccessToken: String, execute: @escaping NetworkRequestExecutor) async throws -> String? {
            let isFirst = tokens.withLock { tokens in
                tokens.append(failedAccessToken)
                return tokens.count == 1
            }
            start.continuation.yield()
            switch behavior {
                case .returnsToken where isFirst:
                    // A task of its own, so that cancellation does not end the wait.
                    await Task { [end] in
                        for await _ in end.stream {}
                    }.value
                case .returnsToken:
                    break
                case let .sendsRequest(url):
                    do {
                        _ = try await execute(URLRequest(url: url))
                    } catch {
                        failure.continuation.yield()
                        throw error
                    }
            }
            return "new"
        }
    }

    /// Accepts the token `new`, and holds the answer to `/refresh`.
    private final class RefreshAPI: Sendable {
        private let received = Mutex<[String]>([])
        private let refreshArrival = AsyncStream<Void>.makeStream()
        private let rejections = AsyncStream<String>.makeStream()
        private let refreshAnswer = DispatchSemaphore(value: 0)

        var paths: [String] {
            received.withLock(\.self)
        }

        func refreshArrived() async {
            for await _ in refreshArrival.stream {
                return
            }
        }

        func answerRefresh() {
            refreshAnswer.signal()
        }

        /// Waits until the server has answered a path with `401`.
        func rejected(_ path: String) async {
            for await rejected in rejections.stream where rejected == path {
                return
            }
        }

        func start() throws -> LoopbackServer {
            try LoopbackServer.start { [self] request, connection in
                received.withLock { $0.append(request.path) }
                if request.path == "/refresh" {
                    refreshArrival.continuation.yield()
                    refreshAnswer.wait()
                    try connection.respond(status: 200)
                } else if request.header("Authorization") == "Bearer new" {
                    try connection.respond(status: 200)
                } else {
                    try connection.respond(status: 401)
                    rejections.continuation.yield(request.path)
                }
            }
        }
    }
#endif
