// watchOS restricts listening sockets, so the loopback tests run on the other platforms.
#if !os(watchOS)
    import Foundation
    import LoopbackTestSupport
    import RoundTrip
    import Testing

    @Suite(.serialized, .timeLimit(.minutes(1))) struct HttpClientDownloadErrorTests {

        @Test func `a rejected download throws with the response`() async throws {
            let server = try LoopbackServer.start { _, connection in
                try connection.respond(status: 503, headers: ["Retry-After": "5"], body: Data("busy".utf8))
            }
            defer { server.stop() }
            let destination = FileManager.default.temporaryDirectory.appendingPathComponent("rejected-\(UUID())")

            let error = await #expect(throws: ApiError.self) {
                _ = try await HttpClient(configuration: .ephemeral).download(request: server.url("/"), to: destination)
            }

            guard case let .invalidStatusCode(status, response) = error else {
                Issue.record("Unexpected error: \(String(describing: error))")
                return
            }
            #expect(status == 503)
            #expect(response?.statusCode == 503)
            #expect(response?.headers["Retry-After"] as? String == "5")
            #expect(response?.data == Data("busy".utf8))
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }
    }
#endif
