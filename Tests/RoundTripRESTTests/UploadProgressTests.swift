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

    @Suite(.serialized, .timeLimit(.minutes(1))) struct UploadProgressTests {
        private static let size = 300_000

        /// The async methods that upload.
        enum Method: CaseIterable, Sendable {
            case httpClientData
            case httpClientFile
            case httpClientMultipart
            case networkServiceFile
            case networkServiceMultipart

            /// Uploads some content.
            /// - returns: The number of bytes in the body
            @discardableResult
            func run(_ content: Data, to url: URL, refresher: any AccessTokenRefresher? = nil, progress: Progress) async throws -> Int64 {
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("Bearer old", forHTTPHeaderField: "Authorization")
                let client = HttpClient(configuration: .ephemeral)
                let service = NetworkService(configuration: .ephemeral, accessTokenRefresher: refresher)
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("progress-\(UUID())")
                try content.write(to: file)
                defer { try? FileManager.default.removeItem(at: file) }
                let body = try #require(try MultipartBody.Builder()).addBinaryPart("name", data: content).build()
                defer { body.cleanup() }
                let bodySize = try Data(contentsOf: body.url).count

                switch self {
                    case .httpClientData:
                        _ = try await client.upload(request: request, data: content, progress: progress)
                    case .httpClientFile:
                        _ = try await client.fileUpload(request: request, from: file, progress: progress)
                    case .httpClientMultipart:
                        _ = try await client.multiPartUpload(request: request, body: body, progress: progress)
                        return Int64(bodySize)
                    case .networkServiceFile:
                        _ = try await service.upload(request: request, fileUrl: file, progress: progress)
                    case .networkServiceMultipart:
                        _ = try await service.multiPartUpload(request: request, body: body, progress: progress)
                        return Int64(bodySize)
                }
                return Int64(content.count)
            }
        }

        @Test(arguments: Method.allCases)
        func `a successful upload ends at 1`(method: Method) async throws {
            let server = try LoopbackServer.start { _, connection in
                try connection.respond(status: 200)
            }
            defer { server.stop() }

            for _ in 0 ..< 10 {
                let progress = Progress(totalUnitCount: 0)
                let size = try await method.run(Data(count: Self.size), to: server.url("/"), progress: progress)
                #expect(progress.totalUnitCount == size)
                #expect(progress.fractionCompleted == 1)
            }
        }

        @Test(arguments: [Method.httpClientData, .httpClientFile, .networkServiceFile])
        func `an upload without content ends at 1`(method: Method) async throws {
            let server = try LoopbackServer.start { _, connection in
                try connection.respond(status: 200)
            }
            defer { server.stop() }
            let progress = Progress(totalUnitCount: 0)

            try await method.run(Data(), to: server.url("/"), progress: progress)

            #expect(progress.fractionCompleted == 1)
        }

        /// Takes a moment to read its total, so that additions which don't exclude each other get lost.
        private final class SlowProgress: Progress, @unchecked Sendable {
            override var totalUnitCount: Int64 {
                get {
                    let count = super.totalUnitCount
                    Thread.sleep(forTimeInterval: 0.002)
                    return count
                }
                set {
                    super.totalUnitCount = newValue
                }
            }

            /// The initializer is unavailable in async code on Linux.
            static func make() -> SlowProgress {
                let progress = SlowProgress(parent: nil, userInfo: nil)
                progress.totalUnitCount = 0
                return progress
            }
        }

        @Test func `an upload through a symbolic link counts the bytes of the file`() async throws {
            let server = try LoopbackServer.start { _, connection in
                try connection.respond(status: 200)
            }
            defer { server.stop() }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("progress-\(UUID())")
            let link = FileManager.default.temporaryDirectory.appendingPathComponent("progress-\(UUID())")
            try Data(count: Self.size).write(to: file)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            defer {
                try? FileManager.default.removeItem(at: link)
                try? FileManager.default.removeItem(at: file)
            }
            var request = URLRequest(url: server.url("/"))
            request.httpMethod = "POST"
            let progress = Progress(totalUnitCount: 0)

            _ = try await HttpClient(configuration: .ephemeral).fileUpload(request: request, from: link, progress: progress)

            #expect(progress.totalUnitCount == Int64(Self.size))
        }

        @Test func `concurrent uploads share a progress`() async throws {
            let server = try LoopbackServer.start { _, connection in
                try connection.respond(status: 200)
            }
            defer { server.stop() }
            let progress = SlowProgress.make()

            // Both clients, because they can share a progress too.
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 0 ..< 8 {
                    group.addTask {
                        let method = index.isMultiple(of: 2) ? Method.httpClientFile : .networkServiceFile
                        try await method.run(Data(count: Self.size), to: server.url("/"), progress: progress)
                    }
                }
                try await group.waitForAll()
            }

            #expect(progress.totalUnitCount == Int64(8 * Self.size))
            #expect(progress.fractionCompleted == 1)
        }

        /// Records a progress at the points where a retried upload could reach 1 too early.
        private final class RecordingRefresher: AccessTokenRefresher {
            let progress = Progress(totalUnitCount: 0)
            let fractions = Mutex<[Double]>([])

            func record() {
                let fraction = progress.fractionCompleted
                fractions.withLock { $0.append(fraction) }
            }

            func refreshAccessToken(after _: String, execute _: @escaping NetworkRequestExecutor) async throws -> String? {
                record()
                return "new"
            }
        }

        @Test(arguments: [Method.networkServiceFile, .networkServiceMultipart])
        func `an upload that is retried counts once`(method: Method) async throws {
            let refresher = RecordingRefresher()
            let server = try LoopbackServer.start { request, connection in
                // The server has the whole body now.
                refresher.record()
                try connection.respond(status: request.header("Authorization") == "Bearer new" ? 200 : 401)
            }
            defer { server.stop() }
            #if canImport(Combine)
                let observation = refresher.progress.observe(\.fractionCompleted) { _, _ in refresher.record() }
                defer { observation.invalidate() }
            #endif

            let size = try await method.run(Data(count: Self.size), to: server.url("/"), refresher: refresher, progress: refresher.progress)

            #expect(refresher.progress.totalUnitCount == size)
            #expect(refresher.progress.fractionCompleted == 1)
            var fractions = refresher.fractions.withLock(\.self)
            while fractions.last == 1 {
                fractions.removeLast()
            }
            #expect(fractions.count >= 3)
            #expect(fractions.allSatisfy { $0 < 1 })
        }

        #if canImport(Combine)
            @Test(arguments: [Method.httpClientFile, .networkServiceFile])
            func `progress never goes backwards and reports the bytes in between`(method: Method) async throws {
                let server = try LoopbackServer.start { request, connection in
                    try connection.respond(status: request.header("Authorization") == "Bearer new" ? 200 : 401)
                }
                defer { server.stop() }
                let refresher = RecordingRefresher()
                let observation = refresher.progress.observe(\.fractionCompleted) { _, _ in refresher.record() }
                defer { observation.invalidate() }

                try await method.run(Data(count: 20_000_000), to: server.url("/"), refresher: refresher, progress: refresher.progress)

                let fractions = refresher.fractions.withLock(\.self)
                #expect(fractions == fractions.sorted())
                #expect(fractions.contains { $0 > 0 && $0 < 0.9 })
                #expect(fractions.last == 1)
            }

            /// Cancelling the parent has always cancelled the transfer on Apple platforms.
            @Test(arguments: Method.allCases)
            func `cancelling the parent progress cancels the upload`(method: Method) async throws {
                let (arrivals, arrival) = AsyncStream<Void>.makeStream()
                let server = try LoopbackServer.start { _, connection in
                    arrival.yield()
                    connection.waitForClose()
                }
                defer { server.stop() }
                let progress = Progress(totalUnitCount: 0)
                let upload = Task { try await method.run(Data(count: 10), to: server.url("/"), progress: progress) }
                for await _ in arrivals {
                    break
                }

                progress.cancel()

                let error = await #expect(throws: (any Error).self) { try await upload.value }
                let apiError = error.map(\.asApiError)
                #expect(apiError.isCancelled)
            }
        #endif
    }
#endif
