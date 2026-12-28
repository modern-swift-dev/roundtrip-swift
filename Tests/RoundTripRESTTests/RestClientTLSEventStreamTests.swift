#if os(Linux)
    import Foundation
    import FoundationNetworking
    import LoopbackTestSupport
    import RoundTrip
    import RoundTripREST
    import Testing

    /// Opens HTTPS event streams. FoundationNetworking aborts the process when it releases a session
    /// that holds an idle TLS connection, so each test opens them in a process of its own.
    @Suite(.serialized, .enabled(if: LoopbackTLSServer.isSupported), .timeLimit(.minutes(2)))
    struct RestClientTLSEventStreamTests {

        enum Service: CaseIterable, Codable, Sendable {
            case networkService
            /// Streams through the default implementation of `NetworkServiceProtocol`.
            case custom

            /// Services live as long as the process, as the README asks for.
            private static let networkServiceInstance = NetworkService(configuration: .ephemeral)
            private static let customInstance = CustomNetworkService()

            func client(_ url: URL) -> RestClient {
                RestClient(
                    baseURLProvider: ServerBaseURL(baseURL: url),
                    apiKeyProvider: NoApiKey(),
                    service: self == .custom ? Self.customInstance : Self.networkServiceInstance,
                    headerProvider: nil
                )
            }
        }

        @Test(arguments: Service.allCases)
        func `completes 100 streams in a row`(service: Service) async throws {
            let server = try LoopbackTLSServer.start { _, connection in
                try connection.respond(
                    status: 200,
                    headers: ["Content-Type": "text/event-stream"],
                    body: Data("data: one\n\ndata: two\n\n".utf8),
                    keepsAlive: true
                )
            }
            defer { server.stop() }

            await #expect(processExitsWith: .success) { [service, url = server.url("/") as URL] in
                for _ in 0 ..< 100 {
                    var received: [String] = []
                    for try await event in try await service.client(url).serverSentEvents(request: EventsRequest()) {
                        received.append(event.data)
                    }
                    #expect(received == ["one", "two"])
                }
            }
        }

        @Test(arguments: Service.allCases)
        func `survives 100 rejected streams in a row`(service: Service) async throws {
            let server = try LoopbackTLSServer.start { _, connection in
                try connection.respond(status: 401, body: Data("denied".utf8), keepsAlive: true)
            }
            defer { server.stop() }

            await #expect(processExitsWith: .success) { [service, url = server.url("/") as URL] in
                for _ in 0 ..< 100 {
                    let error = await #expect(throws: ApiError.self) {
                        _ = try await service.client(url).serverSentEvents(request: EventsRequest())
                    }
                    guard case let .invalidStatusCode(401, response) = error else {
                        Issue.record("Unexpected error: \(String(describing: error))")
                        return
                    }
                    #expect(response?.data == Data("denied".utf8))
                }
            }
        }

        @Test(arguments: Service.allCases)
        func `survives 100 abandoned streams in a row`(service: Service) async throws {
            let server = try LoopbackTLSServer.start { _, connection in
                try connection.writeHead(status: 200, headers: ["Content-Type": "text/event-stream"])
                try connection.write(Data("data: one\n\n".utf8))
                connection.waitForClose()
            }
            defer { server.stop() }

            await #expect(processExitsWith: .success) { [service, url = server.url("/") as URL] in
                for _ in 0 ..< 100 {
                    for try await event in try await service.client(url).serverSentEvents(request: EventsRequest()) {
                        #expect(event.data == "one")
                        break
                    }
                }
            }
        }
    }

    private struct ServerBaseURL: BaseURLProvider { let baseURL: URL? }
    private struct NoApiKey: ApiKeyProvider { let apiKey: String? = nil }

    private struct EventsRequest: URLRequestConvertible {
        func buildRequest(baseUrl: URL?, encoder _: JSONEncoder) throws -> URLRequest {
            guard let baseUrl else {
                throw ApiError.invalidURL
            }
            return URLRequest(url: baseUrl)
        }
    }

    private final class CustomNetworkService: NetworkServiceProtocol {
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

        func invalidate() {}
    }
#endif
