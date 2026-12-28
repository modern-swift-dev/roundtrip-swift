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

    @Suite(.serialized, .timeLimit(.minutes(1))) struct RestClientUploadTests {

        /// The methods that upload, with the file or body they send.
        enum Method: CaseIterable, Sendable {
            case upload
            case postMultipart

            func run(_ request: UploadRequest, on client: RestClient) async throws -> ApiResponse {
                switch self {
                    case .upload:
                        let file = FileManager.default.temporaryDirectory.appendingPathComponent("rest-upload-\(UUID())")
                        try Data("content".utf8).write(to: file)
                        defer { try? FileManager.default.removeItem(at: file) }
                        return try await client.upload(request: request, fileUrl: file)
                    case .postMultipart:
                        return try await client.postMultipart(request: request)
                }
            }
        }

        struct UploadRequest: URLRequestConvertible, MultipartBodyConvertible {
            var method: String?
            var timeout: TimeInterval?

            func buildRequest(baseUrl: URL?, encoder _: JSONEncoder) throws -> URLRequest {
                var request = try URLRequest(url: #require(baseUrl))
                if let method {
                    request.httpMethod = method
                }
                if let timeout {
                    request.timeoutInterval = timeout
                }
                return request
            }

            func multiPartBody(encoder _: JSONEncoder) throws -> MultipartBody {
                try #require(try MultipartBody.Builder()).addBinaryPart("name", data: Data("value".utf8)).build()
            }
        }

        @Test(arguments: Method.allCases)
        func `an upload times out after the timeout of its request`(method: Method) async throws {
            let server = try LoopbackServer.start { _, connection in
                connection.waitForClose()
            }
            defer { server.stop() }

            let error = await #expect(throws: ApiError.self) {
                _ = try await method.run(UploadRequest(method: "POST", timeout: 1), on: Self.client(server))
            }

            guard case .networkUnreachable = error else {
                Issue.record("Unexpected error: \(String(describing: error))")
                return
            }
        }

        @Test(arguments: Method.allCases, [(nil, "POST"), ("GET", "POST"), ("PUT", "PUT"), ("PATCH", "PATCH")] as [(String?, String)])
        func `an upload without a method is sent as POST`(method: Method, httpMethods: (request: String?, sent: String)) async throws {
            let received = Mutex<LoopbackRequest?>(nil)
            let server = try LoopbackServer.start { request, connection in
                received.withLock { $0 = request }
                try connection.respond(status: 200)
            }
            defer { server.stop() }

            _ = try await method.run(UploadRequest(method: httpMethods.request), on: Self.client(server))

            let request = try #require(received.withLock { $0 })
            #expect(request.method == httpMethods.sent)
            #expect(!request.body.isEmpty)
        }

        private static func client(_ server: LoopbackServer) -> RestClient {
            let service = NetworkService(configuration: .ephemeral)
            #if canImport(Combine)
                return RestClient(
                    baseURLProvider: ServerURL(baseURL: server.url("/")),
                    apiKeyProvider: NoApiKey(),
                    service: service,
                    headerProvider: nil,
                    errorSubject: PassthroughSubject<ApiError, Never>()
                )
            #else
                return RestClient(
                    baseURLProvider: ServerURL(baseURL: server.url("/")),
                    apiKeyProvider: NoApiKey(),
                    service: service,
                    headerProvider: nil
                )
            #endif
        }

        private struct ServerURL: BaseURLProvider { let baseURL: URL? }
        private struct NoApiKey: ApiKeyProvider { let apiKey: String? = nil }
    }
#endif
