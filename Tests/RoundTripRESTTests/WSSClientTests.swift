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
        #endif

        @available(*, deprecated)
        @Test func `disconnected client ignores outbound actions`() throws {
            let (session, task) = try webSocketTask()
            defer { task.cancel(with: .goingAway, reason: nil); session.invalidateAndCancel() }
            let client = WSSClient(task: task)
            var eventCount = 0
            let cancellable = client.event.sink { _ in eventCount += 1 }
            client.ping()
            client.send(uuid: UUID(), text: "hello")
            client.send(uuid: UUID(), binary: Data([1, 2, 3]))
            client.disconnect()
            #expect(!client.state.isConnected)
            #expect(eventCount == 0)
            cancellable.cancel()
        }

        private func webSocketTask() throws -> (URLSession, URLSessionWebSocketTask) {
            let session = URLSession(configuration: .ephemeral)
            let url = try #require(URL(string: "wss://example.com/socket"))
            return (session, session.webSocketTask(with: url))
        }
    }
#endif
