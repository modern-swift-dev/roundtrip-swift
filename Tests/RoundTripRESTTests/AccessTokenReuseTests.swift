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

    /// Runs requests against a server that accepts one token at a time, and revokes it on a refresh.
    @Suite(.serialized, .timeLimit(.minutes(1))) struct AccessTokenReuseTests {

        @Test func `a burst of requests with one expired token causes one refresh`() async throws {
            let tokens = TokenServer()
            let server = try tokens.start()
            defer { server.stop() }
            let configuration = URLSessionConfiguration.ephemeral
            // Most requests are still queued when the refresh ends, and are sent with the old token.
            configuration.httpMaximumConnectionsPerHost = 4
            let service = NetworkService(configuration: configuration, accessTokenRefresher: tokens)

            let statuses = try await withThrowingTaskGroup(of: Int.self) { group in
                for _ in 0 ..< 40 {
                    group.addTask {
                        try await service.execute(request: Self.request(server, token: "token-0")).statusCode
                    }
                }
                return try await group.reduce(into: []) { $0.append($1) }
            }

            #expect(statuses == Array(repeating: 200, count: 40))
            #expect(tokens.failedTokens == ["token-0"])
        }

        @Test(arguments: Operation.allCases)
        func `a 401 that arrives after the refresh uses the new token`(operation: Operation) async throws {
            let tokens = TokenServer()
            let server = try tokens.start()
            defer { server.stop() }
            let service = NetworkService(configuration: .ephemeral, accessTokenRefresher: tokens)
            async let late: Void = operation.run(on: service, server: server, path: "/late", token: "token-0")
            await tokens.lateRequestArrived()

            #expect(try await service.execute(request: Self.request(server, token: "token-0")).statusCode == 200)
            tokens.answerLateRequest()

            try await late
            #expect(tokens.failedTokens == ["token-0"])
        }

        @Test(arguments: Operation.allCases)
        func `a new token that is rejected later is refreshed itself`(operation: Operation) async throws {
            let tokens = TokenServer()
            let server = try tokens.start()
            defer { server.stop() }
            let service = NetworkService(configuration: .ephemeral, accessTokenRefresher: tokens)
            _ = try await service.execute(request: Self.request(server, token: "token-0"))
            tokens.expire()

            // The app still sends the first token. The service knows its replacement, which expired too.
            try await operation.run(on: service, server: server, path: "/", token: "token-0")
            #expect(tokens.failedTokens == ["token-0", "token-1"])

            tokens.expire()
            try await operation.run(on: service, server: server, path: "/", token: "token-2")
            #expect(tokens.failedTokens == ["token-0", "token-1", "token-2"])
        }

        @Test func `a refresher that returns the failed token does not cause a loop`() async throws {
            let requests = Mutex(0)
            let server = try LoopbackServer.start { _, connection in
                requests.withLock { $0 += 1 }
                try connection.respond(status: 401)
            }
            defer { server.stop() }
            let service = NetworkService(configuration: .ephemeral, accessTokenRefresher: SameTokenRefresher())

            for _ in 0 ..< 2 {
                #expect(try await service.execute(request: Self.request(server, token: "same")).statusCode == 401)
            }
            #expect(requests.withLock(\.self) <= 5)
        }

        @Test func `a refresher that returned the failed token is asked again`() async throws {
            let tokens = TokenServer()
            let server = try tokens.start()
            defer { server.stop() }
            let service = NetworkService(configuration: .ephemeral, accessTokenRefresher: LateTokenRefresher())

            let statuses = [
                try await service.execute(request: Self.request(server, token: "token-0")).statusCode,
                try await service.execute(request: Self.request(server, token: "token-0")).statusCode
            ]

            #expect(statuses == [401, 200])
        }

        @Test(.timeLimit(.minutes(1))) func `a request with a body stream returns its 401`() async throws {
            let tokens = TokenServer()
            let server = try tokens.start()
            defer { server.stop() }
            let service = NetworkService(configuration: .ephemeral, accessTokenRefresher: tokens)
            var request = Self.request(server, token: "token-0")
            request.httpMethod = "POST"
            request.httpBodyStream = InputStream(data: Data("body".utf8))
            request.setValue("4", forHTTPHeaderField: "Content-Length")
            request.timeoutInterval = 5

            #expect(try await service.execute(request: request).statusCode == 401)
            #expect(tokens.failedTokens.isEmpty)
        }

        @Test(arguments: ["bearer", "BEARER", "Bearer"])
        func `the scheme is matched in any case`(scheme: String) async throws {
            let tokens = TokenServer()
            let server = try tokens.start()
            defer { server.stop() }
            let service = NetworkService(configuration: .ephemeral, accessTokenRefresher: tokens)
            var request = URLRequest(url: server.url("/"))
            request.setValue("\(scheme) token-0", forHTTPHeaderField: "Authorization")

            #expect(try await service.execute(request: request).statusCode == 200)
            #expect(tokens.failedTokens == ["token-0"])
        }

        private static func request(_ server: LoopbackServer, path: String = "/", token: String) -> URLRequest {
            var request = URLRequest(url: server.url(path))
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            return request
        }

        /// The methods that refresh a token. Each has its own way to see the `401`.
        enum Operation: CaseIterable, Sendable {
            case execute
            case serverSentEvents
            case webSocket

            func run(on service: NetworkService, server: LoopbackServer, path: String, token: String) async throws {
                switch self {
                    case .execute:
                        let response = try await service.execute(request: request(server, path: path, token: token))
                        try response.checkForStatusCodeValidity(validStatusCode: [200])
                    case .serverSentEvents:
                        _ = try await service.serverSentEvents(
                            request: request(server, path: path, token: token),
                            validStatusCode: [200]
                        )
                    case .webSocket:
                        var request = request(server, path: path, token: token)
                        request.url = server.url(path, scheme: "ws")
                        _ = try await service.webSocket(request: request)
                }
            }
        }

        /// Returns the failed token at first, as a token store that is not updated yet does.
        private final class LateTokenRefresher: AccessTokenRefresher {
            private let calls = Atomic(0)

            func refreshAccessToken(after failedAccessToken: String, execute _: @escaping NetworkRequestExecutor) async throws -> String? {
                calls.add(1, ordering: .relaxed).oldValue == 0 ? failedAccessToken : "token-1"
            }
        }

        private final class SameTokenRefresher: AccessTokenRefresher {
            func refreshAccessToken(after failedAccessToken: String, execute _: @escaping NetworkRequestExecutor) async throws -> String? {
                failedAccessToken
            }
        }
    }

    /// A server that accepts `token-<n>` for its current generation, and starts a new one on each refresh.
    private final class TokenServer: AccessTokenRefresher {
        private struct State {
            var generation = 1
            var failedTokens: [String] = []
        }

        private let state = Mutex(State())
        private let lateArrivals = AsyncStream<Void>.makeStream()
        private let lateAnswer = DispatchSemaphore(value: 0)

        var failedTokens: [String] {
            state.withLock(\.failedTokens)
        }

        /// Rejects the current token from now on.
        func expire() {
            state.withLock { $0.generation += 1 }
        }

        /// Waits for a request to `/late`, whose rejection the server holds back.
        func lateRequestArrived() async {
            for await _ in lateArrivals.stream {
                return
            }
        }

        func answerLateRequest() {
            lateAnswer.signal()
        }

        func start() throws -> LoopbackServer {
            try LoopbackServer.start { [self] request, connection in
                let isAccepted = state.withLock { request.header("Authorization") == "Bearer token-\($0.generation)" }
                guard isAccepted else {
                    if request.path == "/late" {
                        lateArrivals.continuation.yield()
                        lateAnswer.wait()
                    }
                    try connection.respond(status: 401)
                    return
                }
                if request.header("Upgrade") != nil {
                    try connection.acceptWebSocket(request)
                    connection.waitForClose()
                } else {
                    try connection.respond(status: 200, headers: ["Content-Type": "text/event-stream"])
                }
            }
        }

        func refreshAccessToken(after failedAccessToken: String, execute _: @escaping NetworkRequestExecutor) async throws -> String? {
            state.withLock { state in
                state.failedTokens.append(failedAccessToken)
                // The replacement of `token-<n>` is `token-<n + 1>`, which revokes any other token.
                let failed = Int(failedAccessToken.dropFirst("token-".count)) ?? 0
                state.generation = max(state.generation, failed + 1)
                return "token-\(state.generation)"
            }
        }
    }
#endif
