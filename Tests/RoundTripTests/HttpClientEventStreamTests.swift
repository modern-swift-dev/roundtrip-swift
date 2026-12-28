// watchOS restricts listening sockets, so the loopback tests run on the other platforms.
#if !os(watchOS)
    import Foundation
    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif
    import LoopbackTestSupport
    import RoundTrip
    import Synchronization
    import Testing

    @Suite(.serialized, .timeLimit(.minutes(1))) struct HttpClientEventStreamTests {

        @Test func `a resumed stream reaches the server despite caching headers`() async throws {
            let lastEventIDs = Mutex<[String?]>([])
            let server = try LoopbackServer.start { request, connection in
                lastEventIDs.withLock { $0.append(request.header("Last-Event-ID")) }
                try connection.respond(
                    status: 200,
                    headers: ["Content-Type": "text/event-stream", "Cache-Control": "max-age=600"],
                    body: Data("data: one\n\n".utf8)
                )
            }
            defer { server.stop() }
            let client = HttpClient(configuration: .ephemeral)

            for id in ["1", "2", "3"] {
                var request = URLRequest(url: server.url("/"))
                request.setValue(id, forHTTPHeaderField: "Last-Event-ID")
                for try await _ in try await client.serverSentEvents(request: request) {}
            }

            #expect(lastEventIDs.withLock(\.self) == ["1", "2", "3"])
        }
    }
#endif
