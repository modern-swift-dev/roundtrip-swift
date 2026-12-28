import Foundation
@testable import RoundTrip
import Synchronization
import Testing
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

struct ServerSentEventParserTests {

    private func parse(_ stream: String) -> [ServerSentEvent] {
        parse(Array(stream.utf8))
    }

    private func parse(_ bytes: [UInt8]) -> [ServerSentEvent] {
        var parser = ServerSentEventParser()
        return bytes.compactMap { parser.consume($0) }
    }

    @Test func `dispatches event on blank line`() {
        #expect(parse("data: hello\n\n") == [ServerSentEvent(data: "hello")])
    }

    @Test func `discards incomplete trailing event`() {
        #expect(parse("data: first\n\ndata: second\n") == [ServerSentEvent(data: "first")])
    }

    @Test func `joins data lines with line feed`() {
        #expect(parse("data: one\ndata: two\n\n") == [ServerSentEvent(data: "one\ntwo")])
    }

    @Test func `dispatches empty data field`() {
        #expect(parse("data\n\ndata:\n\n") == [ServerSentEvent(data: ""), ServerSentEvent(data: "")])
    }

    @Test func `skips blocks without data`() {
        #expect(parse("event: ping\n\n: comment\n\ndata: x\n\n") == [ServerSentEvent(data: "x")])
    }

    @Test func `removes only one leading space from value`() {
        #expect(parse("data:  two spaces\ndata:none\n\n") == [ServerSentEvent(data: " two spaces\nnone")])
    }

    @Test func `accepts every line terminator`() {
        let events = parse("data: lf\n\ndata: cr\r\rdata: crlf\r\n\r\n")
        #expect(events.map(\.data) == ["lf", "cr", "crlf"])
    }

    @Test func `applies event type to one event only`() {
        let events = parse("event: update\ndata: a\n\ndata: b\n\n")
        #expect(events.map(\.event) == ["update", "message"])
    }

    @Test func `carries last event ID across events`() {
        let events = parse("id: 1\ndata: a\n\ndata: b\n\nid\ndata: c\n\n")
        #expect(events.map(\.id) == ["1", "1", nil])
    }

    @Test func `ignores ID containing null`() {
        let events = parse("id: 1\n\nid: 2\u{0}\ndata: a\n\n")
        #expect(events.map(\.id) == ["1"])
    }

    @Test func `carries valid retry across events`() {
        let events = parse("retry: 1500\n\ndata: a\n\nretry: 2s\ndata: b\n\nretry: \ndata: c\n\n")
        #expect(events.map(\.retry) == [.milliseconds(1500), .milliseconds(1500), .milliseconds(1500)])
    }

    @Test func `ignores unknown fields and comments`() {
        #expect(parse(": keep-alive\nfoo: bar\ndata: x\n\n") == [ServerSentEvent(data: "x")])
    }

    @Test func `strips leading byte order mark`() {
        let events = parse([0xEF, 0xBB, 0xBF] + Array("data: x\n\n".utf8))
        #expect(events == [ServerSentEvent(data: "x")])
    }

    @Test func `decodes multibyte UTF-8`() {
        #expect(parse("data: café ☕️\n\n") == [ServerSentEvent(data: "café ☕️")])
    }
}

#if !os(watchOS)
    @Suite(.serialized) struct HttpClientServerSentEventsTests {

        @Test(.timeLimit(.minutes(1))) func `streams events across chunks`() async throws {
            let url = EventStreamURLProtocol.register(
                .init(chunks: ["id: 7\nevent: upd", "ate\ndata: {\"a\":1}\r", "\n\r\ndata: done\n\n"])
            )
            let events = try await client().serverSentEvents(request: url)

            var received: [ServerSentEvent] = []
            for try await event in events {
                received.append(event)
            }

            #expect(received == [
                ServerSentEvent(event: "update", data: #"{"a":1}"#, id: "7"),
                ServerSentEvent(data: "done", id: "7")
            ])
        }

        @MainActor @Test(.timeLimit(.minutes(1))) func `delivers every event to the main actor`() async throws {
            let sent = (0 ..< 1000).map(String.init)
            let url = EventStreamURLProtocol.register(.init(chunks: sent.map { "data: \($0)\n\n" }))

            var received: [String] = []
            for try await event in try await client().serverSentEvents(request: url) {
                MainActor.assertIsolated()
                received.append(event.data)
            }

            #expect(received == sent)
        }

        @Test(.timeLimit(.minutes(1))) func `requests event stream`() async throws {
            let url = EventStreamURLProtocol.register(.init(chunks: []))
            let request = try #require(URLRequestBuilder(url: url))
            _ = try await client().serverSentEvents(request: request)

            #expect(EventStreamURLProtocol.request(for: url)?.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        }

        @Test(.timeLimit(.minutes(1))) func `delivers events before stream ends`() async throws {
            let url = EventStreamURLProtocol.register(.init(chunks: ["data: first\n\n"], finishes: false))
            let events = try await client().serverSentEvents(request: url)

            var iterator = events.makeAsyncIterator()
            #expect(try await iterator.next() == ServerSentEvent(data: "first"))
        }

        @Test(.timeLimit(.minutes(1))) func `cancelling during iteration stops loading`() async throws {
            let url = EventStreamURLProtocol.register(.init(chunks: ["data: first\n\n"], finishes: false))
            let stopped = EventStreamURLProtocol.stopped(for: url)
            let events = try await client().serverSentEvents(request: url)
            let (received, receivedContinuation) = AsyncStream<Void>.makeStream()

            let consumer = Task {
                for try await _ in events {
                    receivedContinuation.yield()
                }
            }
            for await _ in received {
                break
            }
            consumer.cancel()

            await stopped.wait()
            #expect(await consumer.result.isFailure)
        }

        @Test(.timeLimit(.minutes(1))) func `cancelling before iteration stops loading`() async throws {
            let url = EventStreamURLProtocol.register(.init(chunks: [], finishes: false))
            let stopped = EventStreamURLProtocol.stopped(for: url)
            let events = try await client().serverSentEvents(request: url)

            let consumer = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                for try await _ in events {}
            }

            await stopped.wait()
            #expect(await consumer.result.isFailure)
        }

        /// The server answers `204` to stop a client from reconnecting.
        @Test(arguments: [503, 204])
        func `rejects unsuccessful status`(status: Int) async {
            let url = EventStreamURLProtocol.register(.init(statusCode: status, chunks: status == 204 ? [] : ["data: x\n\n"]))

            await #expect {
                _ = try await client().serverSentEvents(request: url)
            } throws: { error in
                guard case let .invalidStatusCode(code, _) = error as? ApiError else {
                    return false
                }
                return code == status
            }
        }

        @Test func `rejects other content types`() async {
            let url = EventStreamURLProtocol.register(.init(contentType: "application/json", chunks: ["{}"]))

            await #expect {
                _ = try await client().serverSentEvents(request: url)
            } throws: { error in
                guard case .responseDecodingFailed = error as? ApiError else {
                    return false
                }
                return true
            }
        }

        private func client() -> HttpClient {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [EventStreamURLProtocol.self]
            return HttpClient(configuration: configuration)
        }
    }

    private extension Result {
        var isFailure: Bool {
            if case .failure = self {
                return true
            }
            return false
        }
    }

    /// URLProtocol owns its callback threading. Static stub state is protected by a mutex.
    private final class EventStreamURLProtocol: URLProtocol, @unchecked Sendable {
        struct Stub: Sendable {
            var statusCode = 200
            var contentType = "text/event-stream; charset=utf-8"
            var chunks: [String]
            var finishes = true
        }

        struct Signal: Sendable {
            let stream: AsyncStream<Void>
            let continuation: AsyncStream<Void>.Continuation

            func wait() async {
                for await _ in stream {
                    return
                }
            }
        }

        private struct State {
            var stubs: [URL: Stub] = [:]
            var requests: [URL: URLRequest] = [:]
            var stopSignals: [URL: Signal] = [:]
        }

        private static let state = Mutex(State())

        /// Registers a stub under a unique URL and returns that URL.
        static func register(_ stub: Stub) -> URL {
            // swiftlint:disable:next force_unwrapping
            let url = URL(string: "https://sse.example.com/\(UUID().uuidString)")!
            state.withLock { $0.stubs[url] = stub }
            return url
        }

        static func request(for url: URL) -> URLRequest? {
            state.withLock { $0.requests[url] }
        }

        static func stopped(for url: URL) -> Signal {
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            let signal = Signal(stream: stream, continuation: continuation)
            state.withLock { $0.stopSignals[url] = signal }
            return signal
        }

        override static func canInit(with _: URLRequest) -> Bool {
            true
        }

        override static func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }

        override func startLoading() {
            guard let url = request.url,
                  let stub = Self.state.withLock({ state -> Stub? in
                      state.requests[url] = request
                      return state.stubs[url]
                  }),
                  let response = HTTPURLResponse(
                      url: url,
                      statusCode: stub.statusCode,
                      httpVersion: "HTTP/1.1",
                      headerFields: ["Content-Type": stub.contentType]
                  ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }

            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in stub.chunks {
                client?.urlProtocol(self, didLoad: Data(chunk.utf8))
            }
            if stub.finishes {
                client?.urlProtocolDidFinishLoading(self)
            }
        }

        override func stopLoading() {
            guard let url = request.url else {
                return
            }
            let signal = Self.state.withLock { $0.stopSignals[url] }
            signal?.continuation.yield()
            signal?.continuation.finish()
        }
    }
#endif
