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

    @Suite(.serialized, .timeLimit(.minutes(1))) struct RestClientErrorTests {
        private struct Item: Decodable {
            let id: Int
        }

        /// The methods that decode a response.
        enum Method: CaseIterable, Sendable {
            case execute
            case upload
            case postMultipart

            func run(on client: RestClient) async throws {
                switch self {
                    case .execute:
                        let _: ApiOperationResult<Item> = try await client.execute(request: ItemRequest(), validStatusCode: [200, 204])
                    case .upload:
                        let file = FileManager.default.temporaryDirectory.appendingPathComponent("rest-errors-\(UUID())")
                        try Data("content".utf8).write(to: file)
                        defer { try? FileManager.default.removeItem(at: file) }
                        let _: ApiOperationResult<Item> = try await client.upload(request: ItemRequest(), fileUrl: file, validStatusCode: [200, 204])
                    case .postMultipart:
                        let _: ApiOperationResult<Item> = try await client.postMultipart(request: ItemRequest(), validStatusCode: [200, 204])
                }
            }
        }

        struct ItemRequest: URLRequestConvertible, MultipartBodyConvertible {
            func buildRequest(baseUrl: URL?, encoder _: JSONEncoder) throws -> URLRequest {
                var request = try URLRequest(url: #require(baseUrl))
                request.setValue("Bearer old", forHTTPHeaderField: "Authorization")
                return request
            }

            func multiPartBody(encoder _: JSONEncoder) throws -> MultipartBody {
                try #require(try MultipartBody.Builder()).addBinaryPart("name", data: Data("value".utf8)).build()
            }
        }

        @Test(arguments: Method.allCases, [200, 204])
        func `an empty body throws emptyResponseBody`(method: Method, status: Int) async throws {
            let server = try LoopbackServer.start { _, connection in
                try connection.respond(status: status)
            }
            defer { server.stop() }

            let error = await #expect(throws: ApiError.self) {
                try await method.run(on: Self.client(server))
            }

            guard case .emptyResponseBody = error else {
                Issue.record("Unexpected error: \(String(describing: error))")
                return
            }
        }

        #if canImport(Combine)
            @Test(arguments: Method.allCases)
            func `cancelling during a token refresh reaches the error subject`(method: Method) async throws {
                let server = try LoopbackServer.start { _, connection in
                    try connection.respond(status: 401)
                }
                defer { server.stop() }
                let refresher = WaitingRefresher()
                let subject = PassthroughSubject<ApiError, Never>()
                let published = Mutex<[ApiError]>([])
                let subscription = subject.sink { error in published.withLock { $0.append(error) } }
                defer { subscription.cancel() }
                let client = Self.client(server, refresher: refresher, errorSubject: subject)
                let request = Task { try await method.run(on: client) }
                await refresher.started()

                request.cancel()

                let error = await #expect(throws: ApiError.self) { try await request.value }
                #expect(error.isCancelled)
                #expect(published.withLock { $0.map { Optional($0).isCancelled } } == [true])
            }
        #endif

        @Test(arguments: Method.allCases)
        func `an error of the refresher is thrown unchanged`(method: Method) async throws {
            let server = try LoopbackServer.start { _, connection in
                try connection.respond(status: 401)
            }
            defer { server.stop() }

            await #expect(throws: FailingRefresher.Failure.self) {
                try await method.run(on: Self.client(server, refresher: FailingRefresher()))
            }
        }

        @Test func `a rejected download throws with the response`() async throws {
            let server = try LoopbackServer.start { _, connection in
                try connection.respond(status: 503, headers: ["Retry-After": "5"], body: Data("busy".utf8))
            }
            defer { server.stop() }

            let error = await #expect(throws: ApiError.self) {
                _ = try await NetworkService(configuration: .ephemeral)
                    .download(url: server.url("/"), in: FileManager.default.temporaryDirectory, progress: nil)
            }

            guard case let .invalidStatusCode(503, response) = error else {
                Issue.record("Unexpected error: \(String(describing: error))")
                return
            }
            #expect(response?.headers["Retry-After"] as? String == "5")
            #expect(response?.data == Data("busy".utf8))
        }

        // MARK: Support

        /// Waits until its task is cancelled or the suite's time limit ends.
        private final class WaitingRefresher: AccessTokenRefresher {
            private let start = AsyncStream<Void>.makeStream()

            func started() async {
                for await _ in start.stream {
                    return
                }
            }

            func refreshAccessToken(after _: String, execute _: @escaping NetworkRequestExecutor) async throws -> String? {
                start.continuation.yield()
                try await Task.sleep(for: .seconds(60))
                return nil
            }
        }

        private final class FailingRefresher: AccessTokenRefresher {
            struct Failure: Error {}

            func refreshAccessToken(after _: String, execute _: @escaping NetworkRequestExecutor) async throws -> String? {
                throw Failure()
            }
        }

        #if canImport(Combine)
            private static func client(
                _ server: LoopbackServer,
                refresher: any AccessTokenRefresher? = nil,
                errorSubject: PassthroughSubject<ApiError, Never> = .init()
            ) -> RestClient {
                RestClient(
                    baseURLProvider: ServerURL(baseURL: server.url("/")),
                    apiKeyProvider: NoApiKey(),
                    service: NetworkService(configuration: .ephemeral, accessTokenRefresher: refresher),
                    headerProvider: nil,
                    errorSubject: errorSubject
                )
            }
        #else
            private static func client(_ server: LoopbackServer, refresher: any AccessTokenRefresher? = nil) -> RestClient {
                RestClient(
                    baseURLProvider: ServerURL(baseURL: server.url("/")),
                    apiKeyProvider: NoApiKey(),
                    service: NetworkService(configuration: .ephemeral, accessTokenRefresher: refresher),
                    headerProvider: nil
                )
            }
        #endif

        private struct ServerURL: BaseURLProvider { let baseURL: URL? }
        private struct NoApiKey: ApiKeyProvider { let apiKey: String? = nil }
    }
#endif
