#if canImport(Combine)
    import Combine
    import Foundation
    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif
    import LoopbackTestSupport
    @testable import RoundTripREST
    import Testing

    @MainActor @Suite(.serialized) struct RESTWSSClientTests {
        private enum ObservedEvent: Sendable {
            case connected
            case disconnectedGoingAway
        }

        @available(*, deprecated)
        @Test func `keep alive configuration stores values`() {
            let configuration = WSSClient.KeepAliveConfig(enabled: true, delay: 12.5)
            #expect(configuration.enabled)
            #expect(configuration.delay == 12.5)
        }

        @available(*, deprecated)
        @Test func `delegate publishes connection state changes`() async throws {
            let (session, task) = try webSocketTask()
            defer { task.cancel(with: .goingAway, reason: nil); session.invalidateAndCancel() }
            let client = WSSClient(task: task, keepAlive: .init(enabled: true, delay: 30))
            let (events, continuation) = AsyncStream<ObservedEvent>.makeStream()
            let cancellable = client.event.sink { event in
                switch event {
                    case .connected:
                        continuation.yield(.connected)
                    case .disconnected(.goingAway):
                        continuation.yield(.disconnectedGoingAway)
                    default:
                        break
                }
            }
            defer {
                cancellable.cancel()
                continuation.finish()
            }

            let delegate = try #require(task.delegate as? any URLSessionWebSocketDelegate)
            delegate.urlSession?(session, webSocketTask: task, didOpenWithProtocol: nil)
            for await event in events {
                if case .connected = event {
                    break
                }
            }
            #expect(client.state.isConnected)

            delegate.urlSession?(session, webSocketTask: task, didCloseWith: .goingAway, reason: nil)
            for await event in events {
                if case .disconnectedGoingAway = event {
                    break
                }
            }
            if case .disconnected(.goingAway) = client.state {} else {
                Issue.record("Expected goingAway state")
            }
        }

        @available(*, deprecated)
        @Test func `task delegate does not retain client`() throws {
            let (session, task) = try webSocketTask()
            defer { session.invalidateAndCancel() }
            var client: WSSClient? = WSSClient(task: task)
            let isReleased = { [weak client] in client == nil }

            client = nil

            #expect(isReleased())
        }

        #if !os(watchOS)
            @available(*, deprecated)
            @Test(.timeLimit(.minutes(1))) func `lost connection disconnects and stops keep alive`() async throws {
                let server = try LoopbackServer.start { request, connection in
                    try connection.acceptWebSocket(request)
                    // Drop the connection without a close frame once the client is connected.
                    _ = try connection.readFrame()
                }
                defer { server.stop() }
                let session = URLSession(configuration: .ephemeral)
                defer { session.invalidateAndCancel() }
                let client = WSSClient(
                    task: session.webSocketTask(with: server.url("/", scheme: "ws")),
                    keepAlive: .init(enabled: true, delay: 0.05)
                )
                let (failures, continuation) = AsyncStream<Void>.makeStream()
                var pingCount = 0
                let cancellable = client.event.sink { event in
                    switch event {
                        case .connected:
                            client.send(text: "drop")
                        case .failure:
                            continuation.yield()
                        case .pingFailed,
                             .pingSent:
                            pingCount += 1
                        default:
                            break
                    }
                }
                defer { cancellable.cancel() }

                client.connect()
                for await _ in failures {
                    break
                }

                guard case .disconnected(.abnormalClosure) = client.state else {
                    Issue.record("Expected an abnormal closure, got \(client.state)")
                    return
                }
                // Let the pings sent before the failure complete, then expect no other.
                try await Task.sleep(for: .milliseconds(100))
                pingCount = 0
                try await Task.sleep(for: .milliseconds(300))
                #expect(pingCount == 0)
            }

            @available(*, deprecated)
            @Test(.timeLimit(.minutes(1))) func `disconnecting while the handshake completes never connects`() async throws {
                let accepted = DispatchSemaphore(value: 0)
                let server = try LoopbackServer.start { request, connection in
                    try connection.acceptWebSocket(request)
                    accepted.signal()
                    connection.waitForClose()
                }
                defer { server.stop() }
                let session = URLSession(configuration: .ephemeral)
                defer { session.invalidateAndCancel() }
                var events: [String] = []
                var clients: [WSSClient] = []
                var cancellables: Set<AnyCancellable> = []

                for _ in 0 ..< 20 {
                    let client = WSSClient(
                        task: session.webSocketTask(with: server.url("/", scheme: "ws")),
                        keepAlive: .init(enabled: true, delay: 0.05)
                    )
                    client.event.sink { events.append(label(for: $0)) }.store(in: &cancellables)
                    connectAndDisconnect(client, whileOpening: accepted)
                    clients.append(client)
                }

                // Long enough for `connected` to arrive, and for a keep-alive timer that still runs to send pings.
                try await Task.sleep(for: .milliseconds(200))
                #expect(clients.allSatisfy { !$0.state.isConnected })
                #expect(events.isEmpty)
            }

            /// Occupies the main actor until the server accepts, so that `connected` waits behind `disconnect()`.
            @available(*, deprecated)
            private func connectAndDisconnect(_ client: WSSClient, whileOpening accepted: DispatchSemaphore) {
                client.connect()
                accepted.wait()
                Thread.sleep(forTimeInterval: 0.005)
                client.disconnect()
            }

            @available(*, deprecated)
            @Test(.timeLimit(.minutes(1))) func `sending before connected publishes message failed`() async throws {
                let server = try LoopbackServer.start { request, connection in
                    try connection.acceptWebSocket(request)
                    connection.waitForClose()
                }
                defer { server.stop() }
                let session = URLSession(configuration: .ephemeral)
                defer { session.invalidateAndCancel() }
                let client = WSSClient(task: session.webSocketTask(with: server.url("/", scheme: "ws")))
                let (textId, binaryId) = (UUID(), UUID())

                let events = await events(of: client, count: 3) {
                    client.connect()
                    client.send(uuid: textId, text: "early")
                    client.send(uuid: binaryId, binary: Data([1]))
                }

                #expect(Set(events) == ["connected", "messageFailed:\(textId.uuidString)", "messageFailed:\(binaryId.uuidString)"])
            }

            @available(*, deprecated)
            @Test(.timeLimit(.minutes(1))) func `clean close publishes disconnected without failure`() async throws {
                let server = try LoopbackServer.start { request, connection in
                    try connection.acceptWebSocket(request)
                    try connection.writeClose(code: 1000)
                    connection.waitForClose()
                }
                defer { server.stop() }
                let session = URLSession(configuration: .ephemeral)
                defer { session.invalidateAndCancel() }

                for _ in 0 ..< 20 {
                    let client = WSSClient(task: session.webSocketTask(with: server.url("/", scheme: "ws")))

                    let events = await events(of: client, count: 2) {
                        client.connect()
                    }

                    #expect(events == ["connected", "disconnected:normalClosure"])
                    guard case .disconnected(.normalClosure) = client.state else {
                        Issue.record("Expected a normal closure, got \(client.state)")
                        return
                    }
                }
            }

            @available(*, deprecated)
            @Test(.timeLimit(.minutes(1))) func `second connect loses no message`() async throws {
                let (requested, isConnectedTwice) = (AsyncStream<Void>.makeStream(), DispatchSemaphore(value: 0))
                let server = try LoopbackServer.start { request, connection in
                    requested.continuation.yield()
                    isConnectedTwice.wait()
                    try connection.acceptWebSocket(request, greeting: "first")
                    try connection.writeText("second")
                    connection.waitForClose()
                }
                defer { server.stop() }
                let session = URLSession(configuration: .ephemeral)
                defer { session.invalidateAndCancel() }
                let client = WSSClient(task: session.webSocketTask(with: server.url("/", scheme: "ws")))
                client.connect()
                for await _ in requested.stream {
                    break
                }

                let events = await events(of: client, count: 1, where: { $0.hasPrefix("text:") }, during: {
                    client.connect()
                    isConnectedTwice.signal()
                })

                #expect(events == ["text:first"])
            }

            /// Runs an action, then collects the labels of the next events.
            @available(*, deprecated)
            private func events(
                of client: WSSClient,
                count: Int,
                where isIncluded: @escaping (String) -> Bool = { _ in true },
                during action: () -> Void
            ) async -> [String] {
                let (labels, continuation) = AsyncStream<String>.makeStream()
                let cancellable = client.event.map { self.label(for: $0) }.filter(isIncluded).sink { continuation.yield($0) }
                defer { cancellable.cancel() }
                action()
                var events: [String] = []
                for await label in labels {
                    events.append(label)
                    if events.count == count {
                        break
                    }
                }
                return events
            }
        #endif

        @available(*, deprecated)
        @Test func `disconnected client reports messages as failed`() async throws {
            let (session, task) = try webSocketTask()
            defer { task.cancel(with: .goingAway, reason: nil); session.invalidateAndCancel() }
            let client = WSSClient(task: task)
            let (textId, binaryId) = (UUID(), UUID())
            let (events, continuation) = AsyncStream<String>.makeStream()
            let cancellable = client.event.sink { continuation.yield(label(for: $0)) }
            defer { cancellable.cancel() }
            client.ping()
            client.send(uuid: textId, text: "hello")
            client.send(uuid: binaryId, binary: Data([1, 2, 3]))
            client.disconnect()
            #expect(!client.state.isConnected)
            var iterator = events.makeAsyncIterator()
            #expect(await iterator.next() == "messageFailed:\(textId.uuidString)")
            #expect(await iterator.next() == "messageFailed:\(binaryId.uuidString)")
        }

        private func webSocketTask() throws -> (URLSession, URLSessionWebSocketTask) {
            let session = URLSession(configuration: .ephemeral)
            let url = try #require(URL(string: "wss://example.com/socket"))
            return (session, session.webSocketTask(with: url))
        }

        @available(*, deprecated)
        private func label(for event: WSSClient.WSSEvent) -> String {
            switch event {
                case .connected:
                    "connected"
                case let .disconnected(code):
                    "disconnected:\(label(for: code))"
                case .failure:
                    "failure"
                case .pingSent:
                    "pingSent"
                case .pingFailed:
                    "pingFailed"
                case let .messageSent(id):
                    "messageSent:\(id.uuidString)"
                case let .messageFailed(id, _):
                    "messageFailed:\(id.uuidString)"
                case let .textMessageReceived(text):
                    "text:\(text)"
                case let .binaryMessageReceived(data):
                    "binary:\(data.count)"
                case .unsupportedMessageReceived:
                    "unsupported"
            }
        }

        @available(*, deprecated)
        private func label(for code: URLSessionWebSocketTask.CloseCode) -> String {
            switch code {
                case .goingAway:
                    "goingAway"
                case .normalClosure:
                    "normalClosure"
                default:
                    "\(code.rawValue)"
            }
        }
    }
#endif
