#if canImport(Combine)
    import Combine
    import Foundation
    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif
    import LoopbackTestSupport
    @testable import RoundTrip
    import Testing

    @MainActor @Suite(.serialized) struct WSSClientTests {

        @available(*, deprecated)
        @Test func `keep alive config stores enabled and delay`() {
            let config = WSSClient.KeepAliveConfig(enabled: true, delay: 12.5)

            #expect(config.enabled)
            #expect(config.delay == 12.5)
        }

        @available(*, deprecated)
        @Test func `delegate open and close publish events and update state`() async throws {
            let (session, task) = try makeWebSocketTask()
            defer {
                task.cancel(with: .goingAway, reason: nil)
                session.invalidateAndCancel()
            }

            let client = WSSClient(task: task, keepAlive: .init(enabled: true, delay: 30))
            var events: [String] = []
            await confirmation("delegate callbacks", expectedCount: 2) { eventReceived in
                let (eventStream, continuation) = AsyncStream<String>.makeStream()
                let cancellable = client.event.sink { event in
                    continuation.yield(label(for: event))
                }
                defer {
                    cancellable.cancel()
                    continuation.finish()
                }

                (task.delegate as? any URLSessionWebSocketDelegate)?.urlSession?(session, webSocketTask: task, didOpenWithProtocol: nil)
                eventLoop: for await eventLabel in eventStream {
                    events.append(eventLabel)
                    switch eventLabel {
                        case "connected":
                            eventReceived()
                            (task.delegate as? any URLSessionWebSocketDelegate)?.urlSession?(session, webSocketTask: task, didCloseWith: .goingAway, reason: nil)
                        case "disconnected:goingAway":
                            eventReceived()
                            break eventLoop
                        default:
                            break
                    }
                }
            }
            let isDisconnectedWithGoingAway = if case .disconnected(.goingAway) = client.state {
                true
            } else {
                false
            }
            #expect(isDisconnectedWithGoingAway)
            #expect(events == ["connected", "disconnected:goingAway"])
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
            let (session, task) = try makeWebSocketTask()
            defer {
                task.cancel(with: .goingAway, reason: nil)
                session.invalidateAndCancel()
            }

            let client = WSSClient(task: task)
            var events: [String] = []
            let cancellable = client.event.sink { event in
                events.append(label(for: event))
            }

            let textId = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
            let binaryId = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))

            client.ping()
            client.send(uuid: textId, text: "hello")
            client.send(uuid: binaryId, binary: Data([1, 2, 3]))
            client.disconnect()

            #expect(!client.state.isConnected)
            #expect(events.isEmpty)

            _ = cancellable
        }

        @available(*, deprecated)
        @Test func `releasing client releases delegate ownership`() throws {
            let (session, task) = try makeWebSocketTask()
            defer {
                task.cancel()
                session.invalidateAndCancel()
            }
            var client: WSSClient? = WSSClient(task: task)
            weak let weakClient = client
            #expect(weakClient != nil)
            client = nil
            #expect(weakClient == nil)
        }

        private func makeWebSocketTask() throws -> (URLSession, URLSessionWebSocketTask) {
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
