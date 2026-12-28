// watchOS restricts listening sockets, so the loopback tests run on the other platforms.
#if !os(watchOS) && canImport(Combine)
    import Combine
    import Foundation
    import LoopbackTestSupport
    import RoundTrip
    import Synchronization
    import Testing

    @Suite(.timeLimit(.minutes(1))) struct DownloadPublisherStatusTests {

        private let destination = FileManager.default.temporaryDirectory.appendingPathComponent("download-status-\(UUID())")

        @Test(arguments: [304, 404, 503])
        func `an error status fails and leaves nothing at the destination`(status: Int) async throws {
            let server = try LoopbackServer.start { _, connection in
                try connection.respond(status: status, headers: ["Retry-After": "7"], body: status == 304 ? Data() : Data("error page".utf8))
            }
            defer { server.stop() }
            defer { try? FileManager.default.removeItem(at: destination) }

            let error = await #expect(throws: ApiError.self) {
                try await download(from: server)
            }

            guard case let .invalidStatusCode(code, response) = error else {
                Issue.record("Unexpected error: \(String(describing: error))")
                return
            }
            #expect(code == status)
            #expect(response?.statusCode == status)
            #expect(response?.headers["Retry-After"] as? String == "7")
            #expect(response?.file == nil)
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }

        @Test func `retry delivers the file after a server error`() async throws {
            let requestCount = Mutex(0)
            let server = try LoopbackServer.start { _, connection in
                let count = requestCount.withLock { count in
                    count += 1
                    return count
                }
                if count == 1 {
                    try connection.respond(status: 503, body: Data("error page".utf8))
                } else {
                    try connection.respond(status: 200, body: Data("file".utf8))
                }
            }
            defer { server.stop() }
            defer { try? FileManager.default.removeItem(at: destination) }

            let responses = try HttpClient().download(request: server.url("/"), destination: destination)
                .validateStatus()
                .retry(3)
                .values
            for try await response in responses {
                #expect(response.file == destination)
            }

            #expect(requestCount.withLock { $0 } == 2)
            #expect(try Data(contentsOf: destination) == Data("file".utf8))
        }

        @Test(arguments: [200, 503])
        func `a file at the destination is unchanged and the download fails`(status: Int) async throws {
            let server = try LoopbackServer.start { try $1.respond(status: status, body: Data("new".utf8)) }
            defer { server.stop() }
            try Data("existing".utf8).write(to: destination)
            defer { try? FileManager.default.removeItem(at: destination) }

            await #expect(throws: ApiError.self) {
                try await download(from: server)
            }

            #expect(try Data(contentsOf: destination) == Data("existing".utf8))
        }

        @Test func `the URLSession publisher does not check the status`() async throws {
            let server = try LoopbackServer.start { try $1.respond(status: 503, body: Data("error page".utf8)) }
            defer { server.stop() }
            defer { try? FileManager.default.removeItem(at: destination) }

            // Mocker intercepts the shared session.
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            let publisher = try session.downloadTaskPublisher(for: URLRequest(url: server.url("/")), destination: destination)
            for try await status in publisher.map({ ($0.response as? HTTPURLResponse)?.statusCode }).values {
                #expect(status == 503)
            }

            #expect(try Data(contentsOf: destination) == Data("error page".utf8))
        }

        private func download(from server: LoopbackServer) async throws {
            for try await _ in try HttpClient().download(request: server.url("/"), destination: destination).values {}
        }
    }
#endif
