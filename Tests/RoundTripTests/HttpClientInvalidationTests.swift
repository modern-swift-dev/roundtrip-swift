// watchOS restricts listening sockets, so the loopback tests run on the other platforms.
#if !os(watchOS)
    #if canImport(Combine)
        import Combine
    #endif
    import Foundation
    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif
    import LoopbackTestSupport
    @testable import RoundTrip
    import Synchronization
    import Testing

    @Suite(.serialized, .timeLimit(.minutes(1))) struct HttpClientInvalidationTests {

        /// An async method of the client that starts a task.
        enum Operation: CaseIterable, Sendable {
            case execute
            case upload
            case fileUpload
            case multiPartUpload
            case download
            case serverSentEvents
            case webSocket

            func run(on client: HttpClient, server: LoopbackServer) async throws {
                var post = URLRequest(url: server.url("/"))
                post.httpMethod = "POST"
                switch self {
                    case .execute:
                        _ = try await client.execute(request: server.url("/"))
                    case .upload:
                        _ = try await client.upload(request: post, data: Data("body".utf8))
                    case .fileUpload:
                        let file = FileManager.default.temporaryDirectory.appendingPathComponent("invalidation-\(UUID())")
                        try Data("body".utf8).write(to: file)
                        defer { try? FileManager.default.removeItem(at: file) }
                        _ = try await client.fileUpload(request: post, from: file)
                    case .multiPartUpload:
                        let body = try #require(try MultipartBody.Builder()).addBinaryPart("name", data: Data("value".utf8)).build()
                        _ = try await client.multiPartUpload(request: post, body: body)
                    case .download:
                        let file = FileManager.default.temporaryDirectory.appendingPathComponent("invalidation-\(UUID())")
                        defer { try? FileManager.default.removeItem(at: file) }
                        _ = try await client.download(request: server.url("/"), to: file)
                    case .serverSentEvents:
                        for try await _ in try await client.serverSentEvents(request: server.url("/")) {}
                    case .webSocket:
                        _ = try await client.webSocket(request: server.url("/", scheme: "ws"))
                }
            }
        }

        @Test(arguments: Operation.allCases)
        func `an invalidated client throws a cancellation error`(operation: Operation) async throws {
            let server = try Self.startServer()
            defer { server.stop() }
            let client = HttpClient(configuration: .ephemeral)
            client.invalidate()

            let error = await #expect(throws: URLError.self) {
                try await operation.run(on: client, server: server)
            }
            #expect(error?.code == .cancelled)
        }

        @Test func `an invalidated client works again once it is recreated`() async throws {
            let server = try Self.startServer()
            defer { server.stop() }
            let client = HttpClient(configuration: .ephemeral)

            client.invalidate()
            client.invalidate(recreate: true)

            #expect(try await client.execute(request: server.url("/")).statusCode == 200)
        }

        @Test func `requests survive a client that is recreated all the time`() async throws {
            let server = try Self.startServer()
            defer { server.stop() }
            let client = HttpClient(configuration: .ephemeral)

            await withThrowingTaskGroup(of: Void.self) { group in
                for worker in 0 ..< 8 {
                    group.addTask {
                        for request in 0 ..< 200 {
                            let operation: Operation = (worker + request).isMultiple(of: 2) ? .execute : .serverSentEvents
                            do {
                                try await operation.run(on: client, server: server)
                            } catch let error as URLError where error.code == .cancelled {
                                // The client was recreated while the request ran.
                            }
                        }
                    }
                }
                let recreating = Task {
                    while !Task.isCancelled {
                        client.invalidate(recreate: true)
                        try? await Task.sleep(for: .microseconds(200))
                    }
                }
                await #expect(throws: Never.self) {
                    try await group.waitForAll()
                }
                recreating.cancel()
            }
        }

        @Test func `opening a WebSocket ends when the client is invalidated at the same time`() async throws {
            let server = try LoopbackServer.start { request, connection in
                try connection.acceptWebSocket(request)
                connection.waitForClose()
            }
            defer { server.stop() }
            let client = HttpClient(configuration: .ephemeral)

            let isDone = Mutex(false)
            // The workers can keep every thread of a Swift task busy.
            Thread {
                while !isDone.withLock(\.self) {
                    client.invalidate(recreate: true)
                    Thread.sleep(forTimeInterval: 50e-6)
                }
            }.start()

            await withTaskGroup(of: Void.self) { group in
                for _ in 0 ..< 16 {
                    group.addTask {
                        for _ in 0 ..< 200 {
                            _ = try? await client.webSocket(request: server.url("/", scheme: "ws"))
                        }
                    }
                }
                await group.waitForAll()
            }
            isDone.withLock { $0 = true }
        }

        @Test func `invalidating waits for a task that is being created`() throws {
            let owner = SessionOwner(URLSession(configuration: .ephemeral))
            let url = try #require(URL(string: "http://127.0.0.1:1/"))

            let task = try owner.withSession { session in
                Thread { owner.invalidateAndCancel() }.start()
                // Gives the thread time to invalidate the session, which would end the process below.
                Thread.sleep(forTimeInterval: 0.1)
                return session.dataTask(with: url)
            }
            task.cancel()
        }

        #if !canImport(FoundationNetworking)
            @Test func `invalidating waits for a task that an async method of URLSession creates`() async throws {
                let owner = SessionOwner(URLSession(configuration: .ephemeral))
                let request = try URLRequest(url: #require(URL(string: "http://127.0.0.1:1/")))

                let error = await #expect(throws: URLError.self) {
                    try await owner.withSession { session, delegate in
                        // Invalidating the session here would end the process below.
                        owner.invalidateAndCancel()
                        try await Task.sleep(for: .milliseconds(100))
                        return try await session.bytes(for: request, delegate: delegate)
                    }
                }
                // Port 1 refuses the connection, unless the cancellation comes first.
                #expect(error?.code == .cancelled || error?.code == .cannotConnectToHost)
            }

            @Test func `a cancelled task ends the call when URLSession does not return`() async throws {
                let owner = SessionOwner(URLSession(configuration: .ephemeral))
                let request = try URLRequest(url: #require(URL(string: "http://127.0.0.1:1/")))

                let error = await #expect(throws: URLError.self) {
                    try await owner.withSession { session, delegate in
                        let task = session.dataTask(with: request)
                        task.delegate = delegate
                        task.cancel()
                        // `bytes(for:)` waits like this when it misses the cancellation.
                        try await Task.sleep(for: .seconds(600))
                    }
                }
                #expect(error?.code == .cancelled)
            }

            @Test func `the delegate of the session hears that an async method created a task`() async throws {
                let delegate = RecordingDelegate()
                let owner = SessionOwner(URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil))
                let request = try URLRequest(url: #require(URL(string: "http://127.0.0.1:1/")))

                await #expect(throws: URLError.self) {
                    try await owner.responseBodyBytes(for: request)
                }

                #expect(delegate.createdTasks.withLock { $0 } == 1)
            }

            @Test func `invalidating cancels an event stream that waits for its headers`() async throws {
                let requestReceived = AsyncStream.makeStream(of: Void.self)
                let server = try LoopbackServer.start { _, connection in
                    requestReceived.continuation.yield()
                    connection.waitForClose()
                }
                defer { server.stop() }
                let client = HttpClient(configuration: .ephemeral)
                let stream = Task { _ = try await client.serverSentEvents(request: server.url("/")) }
                for await _ in requestReceived.stream {
                    break
                }

                client.invalidate()

                let error = await #expect(throws: URLError.self) {
                    try await stream.value
                }
                #expect(error?.code == .cancelled)
            }
        #endif

        @Test func `a recreated client keeps its original configuration`() async throws {
            let server = try LoopbackServer.start { request, connection in
                try connection.respond(status: 200, body: Data((request.header("X-Tenant") ?? "none").utf8))
            }
            defer { server.stop() }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpAdditionalHeaders = ["X-Tenant": "first"]
            let client = HttpClient(configuration: configuration)
            configuration.httpAdditionalHeaders = ["X-Tenant": "second"]

            client.invalidate(recreate: true)

            #expect(try await client.execute(request: server.url("/")).data == Data("first".utf8))
        }

        #if canImport(Combine)
            @Test func `publishers use the session of the moment they are subscribed to`() async throws {
                let server = try Self.startServer()
                defer { server.stop() }
                let destination = FileManager.default.temporaryDirectory.appendingPathComponent("invalidation-\(UUID())")
                defer { try? FileManager.default.removeItem(at: destination) }
                let client = HttpClient(configuration: .ephemeral)
                let data: AnyPublisher<ApiResponse, ApiError> = try client.execute(request: server.url("/"))
                let download = try client.download(request: server.url("/"), destination: destination)

                client.invalidate(recreate: true)

                for publisher in [data, download] {
                    var statuses: [Int?] = []
                    for try await response in publisher.values {
                        statuses.append(response.statusCode)
                    }
                    #expect(statuses == [200])
                }
            }

            @Test func `publishers of an invalidated client fail with a cancellation error`() async throws {
                let server = try Self.startServer()
                defer { server.stop() }
                let destination = FileManager.default.temporaryDirectory.appendingPathComponent("invalidation-\(UUID())")
                let client = HttpClient(configuration: .ephemeral)
                let data: AnyPublisher<ApiResponse, ApiError> = try client.execute(request: server.url("/"))
                let download = try client.download(request: server.url("/"), destination: destination)

                client.invalidate()

                for publisher in [data, download] {
                    let error = await #expect(throws: ApiError.self) {
                        for try await _ in publisher.values {}
                    }
                    guard case let .unknown(cause) = error else {
                        Issue.record("Unexpected error: \(String(describing: error))")
                        continue
                    }
                    #expect((cause as? URLError)?.code == .cancelled)
                }
            }

            @available(*, deprecated)
            @MainActor @Test func `an invalidated client makes no web socket client`() {
                let client = HttpClient(configuration: .ephemeral)
                client.invalidate()

                let error = #expect(throws: URLError.self) {
                    try client.webSocketClient(request: #require(URL(string: "ws://127.0.0.1:1/")))
                }
                #expect(error?.code == .cancelled)
            }
        #endif

        private static func startServer() throws -> LoopbackServer {
            try LoopbackServer.start { _, connection in
                try connection.respond(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data("data: one\n\n".utf8))
            }
        }
    }

    private final class RecordingDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        let createdTasks = Mutex(0)

        func urlSession(_: URLSession, didCreateTask _: URLSessionTask) {
            createdTasks.withLock { $0 += 1 }
        }
    }
#endif
