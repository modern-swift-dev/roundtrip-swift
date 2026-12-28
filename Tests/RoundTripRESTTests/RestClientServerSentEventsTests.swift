#if canImport(Combine) && !os(watchOS)
    import Combine
    import Foundation
    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif
    import RoundTrip
    @testable import RoundTripREST
    import Synchronization
    import Testing

    @Suite(.serialized) struct RestClientServerSentEventsTests {

        @Test(.timeLimit(.minutes(1))) func `sends base URL default headers and accept`() async throws {
            let baseURL = Self.uniqueBaseURL()
            StreamURLProtocol.register(baseURL.appendingPathComponent("events")) { _ in .init() }
            let service = makeService()
            defer { service.invalidate() }

            _ = try await client(baseURL: baseURL, service: service, headers: ["X-Test": "value", "Accept": "application/json"])
                .serverSentEvents(request: EventsRequest())

            let request = try #require(StreamURLProtocol.requests(for: baseURL.appendingPathComponent("events")).first)
            #expect(request.url == baseURL.appendingPathComponent("events"))
            #expect(request.value(forHTTPHeaderField: "X-Test") == "value")
            #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        }

        @Test(.timeLimit(.minutes(1))) func `delivers events before stream ends`() async throws {
            let baseURL = Self.uniqueBaseURL()
            StreamURLProtocol.register(baseURL.appendingPathComponent("events")) { _ in
                .init(chunks: ["id: 1\ndata: fir", "st\n\n"], finishes: false)
            }
            let service = makeService()
            defer { service.invalidate() }

            let events = try await client(baseURL: baseURL, service: service).serverSentEvents(request: EventsRequest())

            var iterator = events.makeAsyncIterator()
            #expect(try await iterator.next() == ServerSentEvent(data: "first", id: "1"))
        }

        @Test(.timeLimit(.minutes(1))) func `cancelling iteration cancels task`() async throws {
            let baseURL = Self.uniqueBaseURL()
            let url = baseURL.appendingPathComponent("events")
            StreamURLProtocol.register(url) { _ in .init(chunks: ["data: first\n\n"], finishes: false) }
            let stopped = StreamURLProtocol.stopped(for: url)
            let service = makeService()
            defer { service.invalidate() }
            let events = try await client(baseURL: baseURL, service: service).serverSentEvents(request: EventsRequest())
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

        @Test(.timeLimit(.minutes(1))) func `refreshes expired token once and retries`() async throws {
            let baseURL = Self.uniqueBaseURL()
            let url = baseURL.appendingPathComponent("events")
            StreamURLProtocol.register(url) { request in
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer replacement-token" {
                    return .init(chunks: ["data: ok\n\n"], finishes: false)
                }
                return .init(statusCode: 401, finishes: false)
            }
            let firstStopped = StreamURLProtocol.stopped(for: url)
            let refresher = StreamRefresher()
            let service = makeService(refresher: refresher)
            defer { service.invalidate() }

            let events = try await client(baseURL: baseURL, service: service)
                .serverSentEvents(request: EventsRequest(headers: ["Authorization": "Bearer expired-token"]))

            var iterator = events.makeAsyncIterator()
            #expect(try await iterator.next() == ServerSentEvent(data: "ok"))
            #expect(StreamURLProtocol.authorizationHeaders(for: url) == ["Bearer expired-token", "Bearer replacement-token"])
            #expect(await refresher.failedTokens == ["expired-token"])
            // The retried stream is still open, so only the unauthorized task can have stopped.
            await firstStopped.wait()
        }

        @Test(.timeLimit(.minutes(1))) func `concurrent unauthorized streams share one refresh`() async throws {
            let url = Self.uniqueBaseURL().appendingPathComponent("events")
            StreamURLProtocol.register(url) { request in
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer replacement-token" {
                    return .init(chunks: ["data: ok\n\n"])
                }
                return .init(statusCode: 401)
            }
            let refresher = StreamRefresher(delay: .milliseconds(100))
            let service = makeService(refresher: refresher)
            defer { service.invalidate() }
            let request = {
                var request = URLRequest(url: url)
                request.setValue("Bearer expired-token", forHTTPHeaderField: "Authorization")
                return request
            }()

            try await withThrowingTaskGroup(of: [ServerSentEvent].self) { group in
                for _ in 0 ..< 5 {
                    group.addTask {
                        var received: [ServerSentEvent] = []
                        for try await event in try await service.serverSentEvents(request: request, validStatusCode: [200]) {
                            received.append(event)
                        }
                        return received
                    }
                }
                for try await received in group {
                    #expect(received == [ServerSentEvent(data: "ok")])
                }
            }

            #expect(await refresher.failedTokens == ["expired-token"])
        }

        @Test(.timeLimit(.minutes(1))) func `surfaces second unauthorized without retrying`() async {
            let baseURL = Self.uniqueBaseURL()
            let url = baseURL.appendingPathComponent("events")
            StreamURLProtocol.register(url) { _ in
                .init(statusCode: 401, headers: ["Content-Type": "application/json"], chunks: [#"{"error":"expired"}"#])
            }
            let refresher = StreamRefresher()
            let service = makeService(refresher: refresher)
            defer { service.invalidate() }

            await #expect {
                _ = try await client(baseURL: baseURL, service: service)
                    .serverSentEvents(request: EventsRequest(headers: ["Authorization": "Bearer expired-token"]))
            } throws: { error in
                guard case let .invalidStatusCode(code, response) = error as? ApiError else {
                    return false
                }
                return code == 401 && response?.data == Data(#"{"error":"expired"}"#.utf8)
            }

            #expect(StreamURLProtocol.authorizationHeaders(for: url) == ["Bearer expired-token", "Bearer replacement-token"])
            #expect(await refresher.failedTokens == ["expired-token"])
        }

        @Test(.timeLimit(.minutes(1))) func `invalid status preserves response and publishes error`() async throws {
            let baseURL = Self.uniqueBaseURL()
            StreamURLProtocol.register(baseURL.appendingPathComponent("events")) { _ in
                .init(
                    statusCode: 422,
                    headers: ["Content-Type": "application/json", "X-Request-ID": "request-123"],
                    chunks: ["error ", "body"]
                )
            }
            let service = makeService()
            defer { service.invalidate() }
            let subject = PassthroughSubject<ApiError, Never>()
            var published: [ApiError] = []
            let cancellable = subject.sink { published.append($0) }
            defer { cancellable.cancel() }

            do {
                _ = try await client(baseURL: baseURL, service: service, errorSubject: subject)
                    .serverSentEvents(request: EventsRequest())
                Issue.record("Opening the stream should have thrown")
            } catch {
                assertInvalidStatus(error)
            }

            #expect(published.count == 1)
            if let error = published.first {
                assertInvalidStatus(error)
            }
        }

        @Test(.timeLimit(.minutes(1))) func `rejects other content types and publishes error`() async {
            let baseURL = Self.uniqueBaseURL()
            StreamURLProtocol.register(baseURL.appendingPathComponent("events")) { _ in
                .init(headers: ["Content-Type": "application/json"], chunks: ["{}"])
            }
            let service = makeService()
            defer { service.invalidate() }
            let subject = PassthroughSubject<ApiError, Never>()
            var published: [ApiError] = []
            let cancellable = subject.sink { published.append($0) }
            defer { cancellable.cancel() }

            await #expect {
                _ = try await client(baseURL: baseURL, service: service, errorSubject: subject)
                    .serverSentEvents(request: EventsRequest())
            } throws: { error in
                guard case .responseDecodingFailed = error as? ApiError else {
                    return false
                }
                return true
            }

            #expect(published.count == 1)
        }

        @Test(.timeLimit(.minutes(1))) func `custom network service streams through default implementation`() async throws {
            let baseURL = Self.uniqueBaseURL()
            let url = baseURL.appendingPathComponent("events")
            StreamURLProtocol.register(url) { _ in .init(chunks: ["data: one\n\n", "data: two\n\n"]) }
            let service = MinimalNetworkService()
            defer { service.invalidate() }

            var received: [ServerSentEvent] = []
            for try await event in try await client(baseURL: baseURL, service: service).serverSentEvents(request: EventsRequest()) {
                received.append(event)
            }

            #expect(received == [ServerSentEvent(data: "one"), ServerSentEvent(data: "two")])
            #expect(StreamURLProtocol.requests(for: url).first?.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        }

        private func assertInvalidStatus(_ error: any Error, sourceLocation: SourceLocation = #_sourceLocation) {
            guard case let .invalidStatusCode(code, response) = error as? ApiError else {
                Issue.record("Expected invalid status code error, got \(error)", sourceLocation: sourceLocation)
                return
            }
            #expect(code == 422, sourceLocation: sourceLocation)
            #expect(response?.statusCode == 422, sourceLocation: sourceLocation)
            #expect(response?.data == Data("error body".utf8), sourceLocation: sourceLocation)
            #expect(response?.headers["X-Request-ID"] as? String == "request-123", sourceLocation: sourceLocation)
        }

        private static func uniqueBaseURL() -> URL {
            // swiftlint:disable:next force_unwrapping
            URL(string: "https://sse.example.com/\(UUID().uuidString)")!
        }

        private func makeService(refresher: any AccessTokenRefresher? = nil) -> NetworkService {
            NetworkService(configuration: StreamURLProtocol.configuration(), accessTokenRefresher: refresher)
        }

        private func client(
            baseURL: URL,
            service: any NetworkServiceProtocol,
            headers: [String: String] = [:],
            errorSubject: PassthroughSubject<ApiError, Never> = .init()
        ) -> RestClient {
            RestClient(
                baseURLProvider: StreamBaseURLProvider(baseURL: baseURL),
                apiKeyProvider: StreamApiKeyProvider(),
                service: service,
                headerProvider: StreamHeaderProvider(headers: headers),
                errorSubject: errorSubject
            )
        }
    }

    private struct StreamBaseURLProvider: BaseURLProvider { let baseURL: URL? }
    private struct StreamApiKeyProvider: ApiKeyProvider { let apiKey: String? = nil }
    private struct StreamHeaderProvider: DefaultHttpHeaderProvider {
        let headers: [String: String]
        func provideDefaultHeaders() -> [String: String] {
            headers
        }
    }

    private struct EventsRequest: URLRequestConvertible {
        var headers: [String: String] = [:]

        func buildRequest(baseUrl: URL?, encoder _: JSONEncoder) throws -> URLRequest {
            guard let baseUrl else {
                throw ApiError.invalidURL
            }
            var request = URLRequest(url: baseUrl.appendingPathComponent("events"))
            for (name, value) in headers {
                request.setValue(value, forHTTPHeaderField: name)
            }
            return request
        }
    }

    private actor StreamRefresher: AccessTokenRefresher {
        private(set) var failedTokens: [String] = []
        private let delay: Duration?

        init(delay: Duration? = nil) {
            self.delay = delay
        }

        func refreshAccessToken(after failedAccessToken: String, execute _: @escaping NetworkRequestExecutor) async throws -> String? {
            failedTokens.append(failedAccessToken)
            if let delay {
                try await Task.sleep(for: delay)
            }
            return "replacement-token"
        }
    }

    /// A conformer written before `serverSentEvents(request:validStatusCode:)` existed.
    /// The publisher is immutable and the session is safe to use concurrently.
    private final class MinimalNetworkService: NetworkServiceProtocol, @unchecked Sendable {
        let httpHeaders = Empty<[AnyHashable: Any], Never>().eraseToAnyPublisher()
        let session = URLSession(configuration: StreamURLProtocol.configuration())

        func execute(request _: URLRequest) async throws -> ApiResponse {
            ApiResponse(status: 200)
        }

        func upload(request _: URLRequest, fileUrl _: URL, timeout _: TimeInterval, progress _: Progress?) async throws -> ApiResponse {
            ApiResponse(status: 200)
        }

        func multiPartUpload(request _: URLRequest, body _: MultipartBody, timeout _: TimeInterval, progress _: Progress?) async throws -> ApiResponse {
            ApiResponse(status: 200)
        }

        func download(url _: URL, in _: URL, progress _: Progress?) async throws -> URL {
            throw ApiError.invalidURL
        }

        func cancelAll() {}

        func invalidate() {
            session.invalidateAndCancel()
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
    private final class StreamURLProtocol: URLProtocol, @unchecked Sendable {
        struct Reply: Sendable {
            var statusCode = 200
            var headers = ["Content-Type": "text/event-stream; charset=utf-8"]
            var chunks: [String] = []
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
            var handlers: [URL: @Sendable (URLRequest) -> Reply] = [:]
            var requests: [URL: [URLRequest]] = [:]
            var stopSignals: [URL: Signal] = [:]
        }

        private static let state = Mutex(State())

        static func configuration() -> URLSessionConfiguration {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StreamURLProtocol.self]
            return configuration
        }

        /// Answers each request for `url` with the reply `handler` returns.
        static func register(_ url: URL, handler: @escaping @Sendable (URLRequest) -> Reply) {
            state.withLock { $0.handlers[url] = handler }
        }

        static func requests(for url: URL) -> [URLRequest] {
            state.withLock { $0.requests[url] ?? [] }
        }

        static func authorizationHeaders(for url: URL) -> [String?] {
            requests(for: url).map { $0.value(forHTTPHeaderField: "Authorization") }
        }

        /// Returns a signal raised the first time a request for `url` stops loading.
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
                  let handler = Self.state.withLock({ state -> (@Sendable (URLRequest) -> Reply)? in
                      state.requests[url, default: []].append(request)
                      return state.handlers[url]
                  }) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }

            let reply = handler(request)
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: reply.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: reply.headers
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }

            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in reply.chunks {
                client?.urlProtocol(self, didLoad: Data(chunk.utf8))
            }
            if reply.finishes {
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
