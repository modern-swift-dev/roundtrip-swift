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

    @Suite(.serialized, .timeLimit(.minutes(1))) struct DownloadFileTests {

        /// The clients that download, with the async method they have for it.
        enum Client: CaseIterable, Sendable {
            case httpClient
            case networkService

            /// Downloads into a directory.
            func download(_ url: URL, in directory: URL, progress: Progress? = nil, onStart: (@escaping @Sendable () -> Void) -> Void = { _ in }) async throws -> URL {
                switch self {
                    case .httpClient:
                        let client = HttpClient(configuration: .ephemeral)
                        onStart { client.invalidate() }
                        let destination = directory.appendingPathComponent("file")
                        return try #require(try await client.download(request: url, to: destination, progress: progress).file)
                    case .networkService:
                        let service = NetworkService(configuration: .ephemeral)
                        onStart { service.invalidate() }
                        return try await service.download(url: url, in: directory, progress: progress)
                }
            }
        }

        @Test func `downloads respect the connection limit of the configuration`() async throws {
            let current = Mutex(0)
            let highest = Mutex(0)
            let server = try LoopbackServer.start { _, connection in
                let count = current.withLock { $0 += 1; return $0 }
                highest.withLock { $0 = max($0, count) }
                Thread.sleep(forTimeInterval: 0.02)
                current.withLock { $0 -= 1 }
                try connection.respond(status: 200, body: Data("body".utf8))
            }
            defer { server.stop() }
            let directory = try Self.makeDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpMaximumConnectionsPerHost = 1
            let client = HttpClient(configuration: configuration)

            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 0 ..< 5 {
                    group.addTask {
                        _ = try await client.download(request: server.url("/"), to: directory.appendingPathComponent("\(index)"))
                    }
                }
                try await group.waitForAll()
            }

            #expect(highest.withLock(\.self) == 1)
        }

        @Test(arguments: Client.allCases, [0, 10, 3_000_000])
        func `a download holds the body`(client: Client, size: Int) async throws {
            let body = Data((0 ..< size).map { UInt8(truncatingIfNeeded: $0) })
            let server = try LoopbackServer.start { request, connection in
                if request.path == "/redirect" {
                    try connection.respond(status: 302, headers: ["Location": "/"], body: Data("moved".utf8))
                } else {
                    try connection.respond(status: 200, body: body)
                }
            }
            defer { server.stop() }

            for path in ["/", "/redirect"] {
                let directory = try Self.makeDirectory()
                defer { try? FileManager.default.removeItem(at: directory) }
                let progress = Progress(totalUnitCount: 1)
                let file = try await client.download(server.url(path), in: directory, progress: progress)
                #expect(try Data(contentsOf: file) == body)
                #if !canImport(FoundationNetworking)
                    // FoundationNetworking does not report the progress of a transfer.
                    #expect(progress.fractionCompleted == 1)
                #endif
            }
        }

        /// Invalidating a client cancels its downloads, on whatever session they run.
        @Test(arguments: Client.allCases)
        func `invalidating the client cancels a download`(client: Client) async throws {
            let (arrivals, arrival) = AsyncStream<Void>.makeStream()
            let server = try LoopbackServer.start { _, connection in
                arrival.yield()
                connection.waitForClose()
            }
            defer { server.stop() }
            let directory = try Self.makeDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let invalidate = Mutex<(@Sendable () -> Void)?>(nil)
            let download = Task {
                try await client.download(server.url("/"), in: directory) { action in invalidate.withLock { $0 = action } }
            }
            for await _ in arrivals {
                break
            }

            invalidate.withLock { $0 }?()

            let error = await #expect(throws: (any Error).self) { try await download.value }
            let apiError = error.map(\.asApiError)
            #expect(apiError.isCancelled)
        }

        #if os(Linux)
            /// A download that does not succeed.
            enum Failure: CaseIterable, Sendable {
                case rejectedStatus
                case failedMove
                case cancelled
                case lostConnection
            }

            @Test(arguments: Client.allCases, Failure.allCases)
            func `a failed download leaves no temporary file`(client: Client, failure: Failure) async throws {
                let body = Data(count: 200_000)
                let server = try LoopbackServer.start { _, connection in
                    switch failure {
                        case .rejectedStatus:
                            try connection.respond(status: 503, body: body)
                        case .failedMove:
                            try connection.respond(status: 200, body: body)
                        case .cancelled,
                             .lostConnection:
                            try connection.writeHead(status: 200, headers: ["Content-Length": "\(2 * body.count)"])
                            try connection.write(body)
                            if failure == .cancelled {
                                connection.waitForClose()
                            }
                    }
                }
                defer { server.stop() }
                let directory = try Self.makeDirectory()
                defer { try? FileManager.default.removeItem(at: directory) }
                let destination = failure == .failedMove ? directory.appendingPathComponent("missing") : directory
                let before = try Self.temporaryFiles()

                let download = Task { try await client.download(server.url("/"), in: destination) }
                if failure == .cancelled {
                    // The transfer has started once its file has content.
                    while try Self.temporaryFiles().subtracting(before).allSatisfy({ RoundTripSupport.fileSize(at: $0) ?? 0 == 0 }) {
                        try await Task.sleep(for: .milliseconds(5))
                    }
                    download.cancel()
                }
                await #expect(throws: (any Error).self) { try await download.value }

                // A download of a test that runs at the same time disappears, too.
                let deadline = ContinuousClock.now + .seconds(3)
                var left = try Self.temporaryFiles().subtracting(before)
                while !left.isEmpty, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(10))
                    try left.formIntersection(Self.temporaryFiles())
                }
                #expect(left.isEmpty)
            }

            private static func temporaryFiles() throws -> Set<URL> {
                let directory = FileManager.default.temporaryDirectory
                return try Set(
                    FileManager.default.contentsOfDirectory(atPath: directory.path)
                        .filter { $0.hasSuffix(".tmp") }
                        .map { directory.appendingPathComponent($0) }
                )
            }
        #endif

        private static func makeDirectory() throws -> URL {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("downloads-\(UUID())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            return directory
        }
    }
#endif
