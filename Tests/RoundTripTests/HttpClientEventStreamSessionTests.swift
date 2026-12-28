#if os(Linux)
    import Foundation
    import FoundationNetworking
    import LoopbackTestSupport
    import RoundTrip
    import Synchronization
    import Testing

    /// Event streams run beside the session of their client on Linux.
    @Suite(.serialized, .timeLimit(.minutes(1))) struct HttpClientEventStreamSessionTests {

        @Test func `opens more streams than a session has connections per host`() async throws {
            let server = try Self.startOpenEndedServer()
            defer { server.stop() }
            let client = HttpClient(configuration: .ephemeral)

            var streams: [ServerSentEvents] = []
            for _ in 0 ..< 10 {
                try await streams.append(client.serverSentEvents(request: server.url("/")))
            }

            #expect(streams.count == 10)
        }

        @Test(arguments: [false, true])
        func `an open stream outlasts invalidation`(recreate: Bool) async throws {
            let connections = Mutex<[LoopbackConnection]>([])
            let server = try LoopbackServer.start { _, connection in
                try connection.writeHead(status: 200, headers: ["Content-Type": "text/event-stream"])
                try connection.write(Data("data: one\n\n".utf8))
                connections.withLock { $0.append(connection) }
                connection.waitForClose()
            }
            defer { server.stop() }
            let client = HttpClient(configuration: .ephemeral)
            var iterator = try await client.serverSentEvents(request: server.url("/")).makeAsyncIterator()
            #expect(try await iterator.next()?.data == "one")

            client.invalidate(recreate: recreate)
            try connections.withLock(\.first)?.write(Data("data: two\n\n".utf8))

            #expect(try await iterator.next()?.data == "two")
            if recreate {
                var iterator = try await client.serverSentEvents(request: server.url("/")).makeAsyncIterator()
                #expect(try await iterator.next()?.data == "one")
            } else {
                let error = await #expect(throws: URLError.self) {
                    try await client.serverSentEvents(request: server.url("/"))
                }
                #expect(error?.code == .cancelled)
            }
        }

        @Test func `cancelling a stream at any moment ends it with a cancellation error`() async throws {
            let server = try Self.startOpenEndedServer()
            defer { server.stop() }
            let client = HttpClient(configuration: .ephemeral)
            let url = server.url("/")

            for delay in 0 ..< 300 {
                let task = Task {
                    if delay == 0 {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                    for try await _ in try await client.serverSentEvents(request: url) {}
                }
                // From before the task starts until after the first event.
                for _ in 0 ..< delay * 4 {
                    await Task.yield()
                }
                task.cancel()
                let result = await task.result
                #expect(throws: (any Error).self) {
                    try result.get()
                }
                guard case let .failure(error) = result else {
                    continue
                }
                #expect(error is CancellationError || (error as? URLError)?.code == .cancelled)
            }
        }

        private static func startOpenEndedServer() throws -> LoopbackServer {
            try LoopbackServer.start { _, connection in
                try connection.writeHead(status: 200, headers: ["Content-Type": "text/event-stream"])
                try connection.write(Data("data: one\n\n".utf8))
                connection.waitForClose()
            }
        }
    }
#endif
