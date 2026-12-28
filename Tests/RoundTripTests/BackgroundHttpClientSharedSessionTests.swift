// The system runs a background session for a test process without a host app on macOS only.
#if os(macOS)
    import Foundation
    import LoopbackTestSupport
    @testable import RoundTrip
    import Testing

    /// Clients that share a name, with real background sessions and a loopback server.
    /// On a busy Mac, the system can take a minute to start a transfer.
    @MainActor @Suite(.timeLimit(.minutes(5))) struct BackgroundHttpClientSharedSessionTests {
        private let name = "BackgroundHttpClientSharedSessionTests.\(UUID())"

        @Test func `client that reuses the name of a released client receives its own result`() async throws {
            let server = try LoopbackServer.start { request, connection in
                try connection.respond(status: 200, body: Data(request.path.utf8))
            }
            defer { server.stop() }
            var released: BackgroundHttpClient? = makeClient()
            _ = released
            released = nil

            let client = makeClient()
            defer { client.session.invalidateAndCancel() }
            let events = EventRecorder(client)
            _ = try client.download(urlRequest: server.url("/own"))

            #expect(try await events.nextDownload() == "/own")
        }

        @Test func `client receives the result of a transfer that a released client started`() async throws {
            let server = try HeldServer()
            defer { server.stop() }
            var released: BackgroundHttpClient? = makeClient()
            _ = try released?.download(urlRequest: server.url("/released"))
            await server.waitForRequest()
            released = nil

            let client = makeClient()
            defer { client.session.invalidateAndCancel() }
            let events = EventRecorder(client)
            server.respond()

            #expect(try await events.nextDownload() == "/released")
        }

        @Test func `live clients with the same name receive the results of both`() async throws {
            let server = try LoopbackServer.start { request, connection in
                try connection.respond(status: 200, body: Data(request.path.utf8))
            }
            defer { server.stop() }
            let clients = [makeClient(), makeClient()]
            defer { clients[0].session.invalidateAndCancel() }
            let recorders = clients.map(EventRecorder.init)
            var files: Set<URL> = []
            defer { files.forEach { try? FileManager.default.removeItem(at: $0) } }

            for (index, client) in clients.enumerated() {
                _ = try client.download(urlRequest: server.url("/\(index)"))
                for recorder in recorders {
                    let file = try await recorder.nextFinishedTask().file
                    files.insert(file)
                    #expect(try Data(contentsOf: file) == Data("/\(index)".utf8))
                }
            }
            #expect(files.count == 2)
        }

        private func makeClient() -> BackgroundHttpClient {
            BackgroundHttpClient(name: name, isDiscretionary: false)
        }
    }

    /// A server that answers each request with its path once the test lets it.
    private final class HeldServer: Sendable {
        private let server: LoopbackServer
        private let requests: AsyncStream<Void>
        private let gate = DispatchSemaphore(value: 0)

        init() throws {
            let (requests, continuation) = AsyncStream<Void>.makeStream()
            self.requests = requests
            server = try LoopbackServer.start { [gate] request, connection in
                continuation.yield()
                gate.wait()
                try connection.respond(status: 200, body: Data(request.path.utf8))
            }
        }

        func url(_ path: String) -> URL {
            server.url(path)
        }

        func waitForRequest() async {
            for await _ in requests {
                return
            }
        }

        func respond() {
            gate.signal()
        }

        func stop() {
            gate.signal()
            server.stop()
        }
    }
#endif
