#if !os(watchOS) && canImport(Combine)
    import Foundation
    @testable import RoundTrip
    import Synchronization
    import Testing

    @MainActor @Suite(.serialized) struct BackgroundHttpClientLifetimeTests {
        @Test(.timeLimit(.minutes(1)), arguments: [false, true])
        func `releasing client lets transfer finish unless explicitly cancelled`(cancel: Bool) async throws {
            let (starts, continuation) = AsyncStream<StartedConnection>.makeStream()
            LifetimeURLProtocol.starts.withLock { $0 = continuation }
            defer {
                LifetimeURLProtocol.starts.withLock { $0 = nil }
                continuation.finish()
            }
            let session = makeSession()
            defer { session.urlSession.invalidateAndCancel() }
            var client: BackgroundHttpClient? = BackgroundHttpClient(session: session)
            let isReleased = { [weak client] in client == nil }
            let url = try #require(URL(string: "https://example.com/background-lifetime"))
            let task = try #require(try client?.download(urlRequest: url))
            var iterator = starts.makeAsyncIterator()
            let connection = try #require(await iterator.next())

            client = nil
            #expect(isReleased())
            #expect(task.state == .running)

            let nextClient = BackgroundHttpClient(session: session)
            let events = EventRecorder(nextClient)
            if cancel {
                task.cancel()
                guard case .cancelled = try await events.nextFailure().error else {
                    Issue.record("Expected a cancellation")
                    return
                }
            } else {
                connection.urlProtocol.complete()
                #expect(try await events.nextDownload() == "download")
            }
        }

        @Test(.timeLimit(.minutes(1))) func `a subscriber receives the result of each download that finishes at the same time`() async throws {
            let (starts, continuation) = AsyncStream<StartedConnection>.makeStream()
            LifetimeURLProtocol.starts.withLock { $0 = continuation }
            defer {
                LifetimeURLProtocol.starts.withLock { $0 = nil }
                continuation.finish()
            }
            let session = makeSession()
            defer { session.urlSession.invalidateAndCancel() }
            let client = BackgroundHttpClient(session: session)
            let events = EventRecorder(client)
            let url = try #require(URL(string: "https://example.com/background-lifetime"))
            let identifiers = try (0 ..< 20).map { _ in try client.download(urlRequest: url).taskIdentifier }
            var connections: [StartedConnection] = []
            for await connection in starts {
                connections.append(connection)
                if connections.count == identifiers.count {
                    break
                }
            }

            connections.forEach { $0.urlProtocol.complete() }

            var received: Set<Int> = []
            for _ in identifiers {
                let download = try await events.nextFinishedTask()
                try FileManager.default.removeItem(at: download.file)
                received.insert(download.taskIdentifier)
            }
            #expect(received == Set(identifiers))
        }

        @Test(.timeLimit(.minutes(1))) func `event that arrives without a client goes to the next one`() async throws {
            let session = makeSession()
            defer { session.urlSession.invalidateAndCancel() }
            var released: BackgroundHttpClient? = BackgroundHttpClient(session: session)
            _ = released
            released = nil
            let url = try #require(URL(string: "https://example.com/background-lifetime"))
            for error in [ApiError.networkUnreachable, .cancelled] {
                session.clients.deliver(.failed(.init(
                    sessionId: "session",
                    taskIdentifier: 1,
                    taskDescription: nil,
                    originalURL: url,
                    requestURL: url,
                    error: error
                )))
            }

            let client = BackgroundHttpClient(session: session)
            let events = EventRecorder(client)

            guard case .networkUnreachable = try await events.nextFailure().error, case .cancelled = try await events.nextFailure().error else {
                Issue.record("Expected the events in order")
                return
            }
        }

        private func makeSession() -> BackgroundSession {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [LifetimeURLProtocol.self]
            return BackgroundSession(name: "BackgroundHttpClientLifetimeTests", configuration: configuration)
        }
    }

    private struct StartedConnection: Sendable {
        let urlProtocol: LifetimeURLProtocol
    }

    private final class LifetimeURLProtocol: URLProtocol, @unchecked Sendable {
        static let starts = Mutex<AsyncStream<StartedConnection>.Continuation?>(nil)

        override static func canInit(with request: URLRequest) -> Bool {
            true
        }

        override static func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }

        override func startLoading() {
            Self.starts.withLock { $0 }?.yield(StartedConnection(urlProtocol: self))
        }

        override func stopLoading() {}

        func complete() {
            guard let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
                Issue.record("Invalid fixture request")
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("download".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
#endif
