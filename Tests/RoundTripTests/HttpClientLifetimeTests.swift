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
    import Testing

    @Suite(.serialized, .timeLimit(.minutes(1))) struct HttpClientLifetimeTests {

        #if canImport(Combine)
            @Test func `releasing client releases its session`() async throws {
                weak var delegate: AnyObject?
                autoreleasepool {
                    let client = HttpClient()
                    delegate = client.sessionOwner.session.delegate
                    #expect(delegate != nil)
                }
                for _ in 0 ..< 100 where delegate != nil {
                    try await Task.sleep(for: .milliseconds(20))
                }
                #expect(delegate == nil)
            }

            @Test func `publishers outlive the client`() async throws {
                let server = try LoopbackServer.start { _, connection in
                    try connection.respond(status: 200, body: Data("body".utf8))
                }
                defer { server.stop() }
                let destination = FileManager.default.temporaryDirectory.appendingPathComponent("lifetime-\(UUID())")
                defer { try? FileManager.default.removeItem(at: destination) }

                let data: AnyPublisher<ApiResponse, ApiError> = try HttpClient().execute(request: server.url("/data"))
                let download = try HttpClient().download(request: server.url("/file"), destination: destination)
                // Give a session that is wrongly invalidated the time to close.
                try await Task.sleep(for: .milliseconds(100))

                for try await response in data.values {
                    #expect(response.data == Data("body".utf8))
                }
                for try await response in download.values {
                    #expect(response.file == destination)
                }
                #expect(try Data(contentsOf: destination) == Data("body".utf8))
            }

            @available(*, deprecated)
            @MainActor @Test func `web socket client outlives the client`() async throws {
                let server = try LoopbackServer.start { request, connection in
                    try connection.acceptWebSocket(request, greeting: "hello")
                    _ = try connection.readFrame()
                }
                defer { server.stop() }
                let socket = try HttpClient().webSocketClient(request: server.url("/", scheme: "ws"))
                try await Task.sleep(for: .milliseconds(100))
                let (messages, continuation) = AsyncStream<String>.makeStream()
                let cancellable = socket.event.sink { event in
                    switch event {
                        case let .textMessageReceived(text):
                            continuation.yield(text)
                        case let .failure(error):
                            continuation.yield("\(error)")
                        default:
                            break
                    }
                }
                defer { cancellable.cancel() }

                socket.connect()

                var iterator = messages.makeAsyncIterator()
                #expect(await iterator.next() == "hello")
            }
        #endif

        @Test func `requests outlive the client`() async throws {
            let server = try LoopbackServer.start { _, connection in
                Thread.sleep(forTimeInterval: 0.2)
                try connection.respond(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data("data: one\n\n".utf8))
            }
            defer { server.stop() }

            #expect(try await HttpClient().execute(request: server.url("/")).statusCode == 200)
            var upload = URLRequest(url: server.url("/"))
            upload.httpMethod = "POST"
            #expect(try await HttpClient().upload(request: upload, data: Data("body".utf8)).statusCode == 200)

            let events = try await HttpClient().serverSentEvents(request: server.url("/"))
            var received: [String] = []
            for try await event in events {
                received.append(event.data)
            }
            #expect(received == ["one"])
        }
    }
#endif
