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

    /// Uploads files that cannot be sent. `URLSession` sends an empty body for some of them.
    @Suite(.serialized, .timeLimit(.minutes(1))) struct MissingUploadFileTests {

        enum Source: CaseIterable, Sendable {
            case missing
            case unreadable
            case directory

            func make() throws -> URL {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID())")
                switch self {
                    case .missing:
                        break
                    case .unreadable:
                        try Data("body".utf8).write(to: url)
                        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
                    case .directory:
                        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                }
                return url
            }
        }

        /// The sources that this process cannot read. The root user of a container reads any file.
        static let sources = Source.allCases.filter { $0 != .unreadable || getuid() != 0 }

        /// Records the bodies it receives.
        private final class Recorder: Sendable {
            let bodies = Mutex<[Data]>([])

            func start(status: Int = 200) throws -> LoopbackServer {
                try LoopbackServer.start { request, connection in
                    self.bodies.withLock { $0.append(request.body) }
                    try connection.respond(status: status)
                }
            }
        }

        @Test(arguments: sources)
        func `uploads fail before anything is sent`(source: Source) async throws {
            let recorder = Recorder()
            let server = try recorder.start()
            defer { server.stop() }
            let file = try source.make()
            defer { try? FileManager.default.removeItem(at: file) }
            let request = Self.post(server)

            await Self.expectFileNotFound(file) {
                _ = try await HttpClient(configuration: .ephemeral).fileUpload(request: request, from: file)
            }
            await Self.expectFileNotFound(file) {
                _ = try await NetworkService(configuration: .ephemeral).upload(request: request, fileUrl: file, timeout: 5, progress: nil)
            }
            #expect(recorder.bodies.withLock(\.count) == 0)
        }

        @Test func `a multipart body uploads once`() async throws {
            let recorder = Recorder()
            let server = try recorder.start()
            defer { server.stop() }
            let request = Self.post(server)

            let first = try Self.body()
            _ = try await HttpClient(configuration: .ephemeral).multiPartUpload(request: request, body: first)
            await Self.expectFileNotFound(first.url) {
                _ = try await HttpClient(configuration: .ephemeral).multiPartUpload(request: request, body: first)
            }
            let second = try Self.body()
            _ = try await NetworkService(configuration: .ephemeral).multiPartUpload(request: request, body: second, progress: nil)
            await Self.expectFileNotFound(second.url) {
                _ = try await NetworkService(configuration: .ephemeral).multiPartUpload(request: request, body: second, progress: nil)
            }

            #expect(recorder.bodies.withLock { $0.map(\.isEmpty) } == [false, false])
        }

        @Test func `a file that is lost during a token refresh is not sent again`() async throws {
            let recorder = Recorder()
            let server = try recorder.start(status: 401)
            defer { server.stop() }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID())")
            try Data("body".utf8).write(to: file)
            let refresher = DeletingRefresher(file: file)
            let service = NetworkService(configuration: .ephemeral, accessTokenRefresher: refresher)
            var request = Self.post(server)
            request.setValue("Bearer old", forHTTPHeaderField: "Authorization")

            await Self.expectFileNotFound(file) { [request] in
                _ = try await service.upload(request: request, fileUrl: file, timeout: 5, progress: nil)
            }
            #expect(recorder.bodies.withLock(\.self) == [Data("body".utf8)])
        }

        #if canImport(Combine)
            @Test(arguments: sources)
            func `the upload publisher fails before anything is sent`(source: Source) async throws {
                let recorder = Recorder()
                let server = try recorder.start()
                defer { server.stop() }
                let file = try source.make()
                defer { try? FileManager.default.removeItem(at: file) }
                let publisher = try URLSession.shared.fileUploadTaskPublisher(for: Self.post(server), file: file)
                    .map(\.response)

                let error = await #expect(throws: URLError.self) {
                    for try await _ in publisher.values {}
                }

                #expect(error?.code == .fileDoesNotExist)
                #expect(recorder.bodies.withLock(\.count) == 0)
            }
        #endif

        private final class DeletingRefresher: AccessTokenRefresher {
            private let file: URL

            init(file: URL) {
                self.file = file
            }

            func refreshAccessToken(after _: String, execute _: @escaping NetworkRequestExecutor) async throws -> String? {
                try FileManager.default.removeItem(at: file)
                return "new"
            }
        }

        private static func post(_ server: LoopbackServer) -> URLRequest {
            var request = URLRequest(url: server.url("/"))
            request.httpMethod = "POST"
            request.timeoutInterval = 5
            return request
        }

        private static func body() throws -> MultipartBody {
            try #require(try MultipartBody.Builder()).addBinaryPart("name", data: Data("value".utf8)).build()
        }

        private static func expectFileNotFound(_ file: URL, _ upload: () async throws -> Void) async {
            let error = await #expect(throws: ApiError.self) { try await upload() }
            guard case let .fileNotFound(url) = error else {
                Issue.record("Unexpected error: \(String(describing: error))")
                return
            }
            #expect(url == file)
        }
    }
#endif
