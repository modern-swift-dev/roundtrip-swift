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

        @Test func `a stream that is cut off between two chunks delivers every event`() async throws {
            let server = try LoopbackServer.start { _, connection in
                try connection.writeHead(status: 200, headers: ["Content-Type": "text/event-stream", "Transfer-Encoding": "chunked"])
                for id in 1 ... 5 {
                    try connection.write(Data("9\r\ndata: \(id)\n\n\r\n".utf8))
                }
                // The connection closes without the empty chunk that ends a response.
            }
            defer { server.stop() }
            let client = HttpClient(configuration: .ephemeral)

            for _ in 0 ..< 50 {
                var received: [String] = []
                var failure: any Error?
                do {
                    for try await event in try await client.serverSentEvents(request: server.url("/")) {
                        received.append(event.data)
                    }
                } catch {
                    failure = error
                }

                #expect(received == ["1", "2", "3", "4", "5"])
                #if os(Linux)
                    #expect(failure != nil)
                #else
                    // `URLSession` does not report the cut, as the documentation of `ServerSentEvents` says.
                    #expect(failure == nil)
                #endif
            }
        }
    }
#endif
