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

        @Test func `a stopped reader stops the server, then gets what arrived and an error`() async throws {
            let sentMegabytes = Mutex(0)
            let (stopped, stop) = AsyncStream<Void>.makeStream()
            let server = try LoopbackServer.start { _, connection in
                defer { stop.finish() }
                try connection.writeHead(status: 200, headers: ["Content-Type": "text/event-stream"])
                let event = Data("data: ".utf8) + Data(repeating: UInt8(ascii: "x"), count: 1 << 20) + Data("\n\n".utf8)
                // Far more than the client and the sockets can hold.
                for _ in 0 ..< 128 {
                    try connection.write(event)
                    sentMegabytes.withLock { $0 += 1 }
                }
            }
            defer { server.stop() }
            var iterator = try await HttpClient(configuration: .ephemeral).serverSentEvents(request: server.url("/")).makeAsyncIterator()

            // Nobody reads until the server had to stop.
            for await _ in stopped {}

            #expect((16 ..< 64).contains(sentMegabytes.withLock(\.self)))
            var received = 0
            let error = await #expect(throws: URLError.self) {
                while let event = try await iterator.next() {
                    #expect(event.data.utf8.count == 1 << 20)
                    received += 1
                }
            }
            #expect(received >= 15)
            #expect(error?.code == .dataLengthExceedsMaximum)
            #expect(error?.localizedDescription.contains("too slowly") == true)
        }

        @Test func `a reader that keeps up reads more than may wait`() async throws {
            let megabytes = 24
            let read = DispatchSemaphore(value: 1)
            let server = try LoopbackServer.start { _, connection in
                try connection.writeHead(status: 200, headers: ["Content-Type": "text/event-stream"])
                let event = Data("data: ".utf8) + Data(repeating: UInt8(ascii: "x"), count: 1 << 20) + Data("\n\n".utf8)
                for _ in 0 ..< megabytes {
                    read.wait()
                    try connection.write(event)
                }
            }
            defer { server.stop() }

            var received = 0
            for try await event in try await HttpClient(configuration: .ephemeral).serverSentEvents(request: server.url("/")) {
                #expect(event.data.utf8.count == 1 << 20)
                received += 1
                read.signal()
            }

            #expect(received == megabytes)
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
