#if os(Linux)
    import Foundation
    import FoundationNetworking
    import LoopbackTestSupport
    import RoundTrip
    import Testing

    /// Opens HTTPS event streams. FoundationNetworking aborts the process when it releases a session
    /// that holds an idle TLS connection, so each test opens them in a process of its own.
    @Suite(.serialized, .enabled(if: LoopbackTLSServer.isSupported), .timeLimit(.minutes(2)))
    struct HttpClientTLSEventStreamTests {

        /// Lives as long as the process, as the README asks for.
        private static let client = HttpClient(configuration: .ephemeral)

        @Test func `completes 100 streams in a row`() async throws {
            let server = try LoopbackTLSServer.start { _, connection in
                try connection.respond(
                    status: 200,
                    headers: ["Content-Type": "text/event-stream"],
                    body: Data("data: one\n\ndata: two\n\n".utf8),
                    keepsAlive: true
                )
            }
            defer { server.stop() }

            await #expect(processExitsWith: .success) { [url = server.url("/") as URL] in
                for _ in 0 ..< 100 {
                    var received: [String] = []
                    for try await event in try await Self.client.serverSentEvents(request: url) {
                        received.append(event.data)
                    }
                    #expect(received == ["one", "two"])
                }
            }
        }

        @Test func `survives 100 rejected streams in a row`() async throws {
            let server = try LoopbackTLSServer.start { _, connection in
                try connection.respond(status: 401, body: Data("denied".utf8), keepsAlive: true)
            }
            defer { server.stop() }

            await #expect(processExitsWith: .success) { [url = server.url("/") as URL] in
                for _ in 0 ..< 100 {
                    let error = await #expect(throws: ApiError.self) {
                        _ = try await Self.client.serverSentEvents(request: url)
                    }
                    #expect(error?.statusCode == 401)
                }
            }
        }

        @Test func `survives 100 abandoned streams in a row`() async throws {
            let server = try LoopbackTLSServer.start { _, connection in
                try connection.writeHead(status: 200, headers: ["Content-Type": "text/event-stream"])
                try connection.write(Data("data: one\n\n".utf8))
                connection.waitForClose()
            }
            defer { server.stop() }

            await #expect(processExitsWith: .success) { [url = server.url("/") as URL] in
                for _ in 0 ..< 100 {
                    for try await event in try await Self.client.serverSentEvents(request: url) {
                        #expect(event.data == "one")
                        break
                    }
                }
            }
        }
    }

    private extension ApiError {
        var statusCode: Int? {
            guard case let .invalidStatusCode(code, _) = self else {
                return nil
            }
            return code
        }
    }
#endif
