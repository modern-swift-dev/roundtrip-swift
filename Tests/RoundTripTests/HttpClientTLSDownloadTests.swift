#if os(Linux)
    import Foundation
    import FoundationNetworking
    import LoopbackTestSupport
    import RoundTrip
    import Testing

    /// Downloads over HTTPS. FoundationNetworking aborts the process when it releases a session that
    /// holds an idle TLS connection, so the test downloads in a process of its own.
    @Suite(.enabled(if: LoopbackTLSServer.isSupported), .timeLimit(.minutes(2)))
    struct HttpClientTLSDownloadTests {

        /// Lives as long as the process, as the README asks for.
        private static let client = HttpClient(configuration: .ephemeral)

        @Test func `completes and rejects 100 downloads in a row`() async throws {
            let server = try LoopbackTLSServer.start { request, connection in
                try connection.respond(status: request.path == "/" ? 200 : 404, body: Data("body".utf8), keepsAlive: true)
            }
            defer { server.stop() }

            await #expect(processExitsWith: .success) { [found = server.url("/") as URL, missing = server.url("/missing") as URL] in
                for _ in 0 ..< 50 {
                    let file = FileManager.default.temporaryDirectory.appendingPathComponent("download-\(UUID())")
                    let response = try await Self.client.download(request: found, to: file)
                    #expect(response.statusCode == 200)
                    #expect(try Data(contentsOf: file) == Data("body".utf8))
                    try FileManager.default.removeItem(at: file)

                    await #expect(throws: ApiError.self) {
                        try await Self.client.download(request: missing, to: file)
                    }
                }
            }
        }
    }
#endif
