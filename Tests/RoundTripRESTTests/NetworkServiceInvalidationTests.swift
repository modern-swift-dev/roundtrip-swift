// watchOS restricts listening sockets, so the loopback tests run on the other platforms.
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
    import RoundTripREST
    import Synchronization
    import Testing

    @Suite(.serialized, .timeLimit(.minutes(1))) struct NetworkServiceInvalidationTests {

        /// An async method of the service that starts a task.
        enum Operation: CaseIterable, Sendable {
            case execute
            case upload
            case multiPartUpload
            case download
            case serverSentEvents
            case webSocket

            func run(on service: NetworkService, server: LoopbackServer, headers: [String: String] = [:]) async throws {
                var request = URLRequest(url: server.url("/", scheme: self == .webSocket ? "ws" : "http"))
                request.allHTTPHeaderFields = headers
                switch self {
                    case .execute:
                        _ = try await service.execute(request: request)
                    case .upload:
                        request.httpMethod = "POST"
                        let file = FileManager.default.temporaryDirectory.appendingPathComponent("invalidation-\(UUID())")
                        try Data("body".utf8).write(to: file)
                        defer { try? FileManager.default.removeItem(at: file) }
                        _ = try await service.upload(request: request, fileUrl: file, progress: nil)
                    case .multiPartUpload:
                        request.httpMethod = "POST"
                        let body = try #require(try MultipartBody.Builder()).addBinaryPart("name", data: Data("value".utf8)).build()
                        _ = try await service.multiPartUpload(request: request, body: body, progress: nil)
                    case .download:
                        _ = try await service.download(url: server.url("/"), in: FileManager.default.temporaryDirectory, progress: nil)
                    case .serverSentEvents:
                        _ = try await service.serverSentEvents(request: request, validStatusCode: [200])
                    case .webSocket:
                        _ = try await service.webSocket(request: request)
                }
            }
        }

        /// Invalidates the service while its request waits for the new token.
        private final class InvalidatingRefresher: AccessTokenRefresher {
            private let service = Mutex<NetworkService?>(nil)

            func invalidate(_ service: NetworkService) {
                self.service.withLock { $0 = service }
            }

            func refreshAccessToken(after _: String, execute _: @escaping NetworkRequestExecutor) async throws -> String? {
                service.withLock { service in
                    service?.invalidate()
                    service = nil
                }
                return "new"
            }
        }

        @Test(arguments: Operation.allCases)
        func `an invalidated service throws a cancellation error`(operation: Operation) async throws {
            let server = try LoopbackServer.start { _, connection in
                try connection.respond(status: 200)
            }
            defer { server.stop() }
            let service = NetworkService(configuration: .ephemeral)
            service.invalidate()

            let error = await #expect(throws: ApiError.self) {
                try await operation.run(on: service, server: server)
            }
            #expect(error.isCancelled)
        }

        @Test(arguments: Operation.allCases.filter { $0 != .download })
        func `invalidating during a token refresh cancels the request`(operation: Operation) async throws {
            let server = try LoopbackServer.start { _, connection in
                try connection.respond(status: 401)
            }
            defer { server.stop() }
            let refresher = InvalidatingRefresher()
            let service = NetworkService(configuration: .ephemeral, accessTokenRefresher: refresher)
            refresher.invalidate(service)

            let error = await #expect(throws: ApiError.self) {
                try await operation.run(on: service, server: server, headers: ["Authorization": "Bearer old"])
            }
            #expect(error.isCancelled)
        }

        #if canImport(Combine)
            @available(*, deprecated)
            @MainActor @Test func `an invalidated service makes no web socket client`() {
                let service = NetworkService(configuration: .ephemeral)
                service.invalidate()
                let client = RestClient(
                    baseURLProvider: LocalBaseURL(),
                    apiKeyProvider: NoApiKey(),
                    service: service,
                    headerProvider: nil,
                    errorSubject: PassthroughSubject<ApiError, Never>()
                )

                let error = #expect(throws: ApiError.self) {
                    try client.webSocketClient(request: #require(URL(string: "ws://127.0.0.1:1/")), keepAlive: nil)
                }
                #expect(error.isCancelled)
            }
        #endif

        private struct LocalBaseURL: BaseURLProvider { let baseURL = URL(string: "ws://127.0.0.1:1") }
        private struct NoApiKey: ApiKeyProvider { let apiKey: String? = nil }
    }

    private extension ApiError? {
        var isCancelled: Bool {
            if case .cancelled = self {
                return true
            }
            return false
        }
    }
#endif
