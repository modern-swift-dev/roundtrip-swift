// watchOS restricts listening sockets, so the loopback tests run on the other platforms.
#if !os(watchOS)
    #if canImport(Combine)
        import Combine
    #endif
    import Foundation
    import LoopbackTestSupport
    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif
    import RoundTrip
    import RoundTripREST
    import Synchronization
    import Testing

    /// Runs the client API that generated clients use against a real server on every platform,
    /// Linux included: a REST call, a server-sent event stream and a WebSocket message exchange.
    @Suite(.serialized, .timeLimit(.minutes(1))) struct LoopbackIntegrationTests {

        private struct Item: Codable, Equatable {
            let id: Int
            let name: String
        }

        // MARK: REST

        @Test func `executes request and decodes response`() async throws {
            let received = Mutex<LoopbackRequest?>(nil)
            let server = try LoopbackServer.start { request, connection in
                received.withLock { $0 = request }
                try connection.respond(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: request.body
                )
            }
            defer { server.stop() }

            let item = Item(id: 7, name: "seven")
            let result: ApiOperationResult<Item> = try await client(server, headers: ["X-Test": "value"])
                .execute(request: LoopbackRequestSpec(method: "POST", path: "/items", body: JSONEncoder().encode(item)))

            #expect(result.value == item)
            #expect(result.response?.statusCode == 200)
            let request = try #require(received.withLock { $0 })
            #expect(request.method == "POST")
            #expect(request.path == "/api/items")
            #expect(request.header("X-Test") == "value")
        }

        @Test func `rejects unexpected status with response`() async throws {
            let server = try LoopbackServer.start { _, connection in
                try connection.respond(status: 404, body: Data("missing".utf8))
            }
            defer { server.stop() }

            await #expect {
                _ = try await client(server).execute(request: LoopbackRequestSpec(path: "/missing"), validStatusCode: [200])
            } throws: { error in
                guard case let .invalidStatusCode(code, response) = error as? ApiError else {
                    return false
                }
                return code == 404 && response?.data == Data("missing".utf8)
            }
        }

        @Test func `refreshes expired access token and retries`() async throws {
            let server = try LoopbackServer.start { request, connection in
                if request.header("Authorization") == "Bearer fresh" {
                    try connection.respond(status: 200, body: Data(#"{"id":1,"name":"one"}"#.utf8))
                } else {
                    try connection.respond(status: 401)
                }
            }
            defer { server.stop() }
            let service = NetworkService(configuration: .ephemeral, accessTokenRefresher: FreshTokenRefresher())
            defer { service.invalidate() }

            let result: ApiOperationResult<Item> = try await client(server, service: service)
                .execute(request: LoopbackRequestSpec(path: "/items/1", headers: ["Authorization": "Bearer expired"]))

            #expect(result.value == Item(id: 1, name: "one"))
        }

        @Test func `post multipart request carries its body`() async throws {
            let received = Mutex<[LoopbackRequest]>([])
            let server = try LoopbackServer.start { request, connection in
                received.withLock { $0.append(request) }
                try connection.respond(status: 200)
            }
            defer { server.stop() }
            let builder = try #require(try MultipartBody.Builder())
            let body = try builder.addBinaryPart("file", fileName: "a.txt", data: Data("content".utf8)).build()
            defer { body.cleanup() }
            let expected = try Data(contentsOf: body.url)

            var request = URLRequest(url: server.url("/upload"))
            try request.postMultipart(authorizations: "token", body: body, isBearerToken: true)
            // An upload from the file sends the body once, and removes the file.
            let service = NetworkService(configuration: .ephemeral)
            _ = try await service.multiPartUpload(request: request, body: body, progress: nil)
            #expect(!FileManager.default.fileExists(atPath: body.url.path))
            _ = try await service.execute(request: request)

            let requests = received.withLock { $0 }
            #expect(requests.count == 2)
            for request in requests {
                #expect(request.method == "POST")
                #expect(request.header("Content-Type") == body.contentType)
                #expect(request.header("Authorization") == "Bearer token")
                #expect(request.body == expected)
            }
        }

        /// An upload whose request sets only what the test gives it.
        private struct Upload: URLRequestConvertible, MultipartBodyConvertible {
            var method: String?
            var accept: String?

            func buildRequest(baseUrl: URL?, encoder _: JSONEncoder) throws -> URLRequest {
                var request = try URLRequest(url: #require(baseUrl).appending(path: "upload"))
                if let method {
                    request.httpMethod = method
                }
                if let accept {
                    request.setValue(accept, forHTTPHeaderField: "Accept")
                }
                return request
            }

            func multiPartBody(encoder _: JSONEncoder) throws -> MultipartBody {
                try #require(try MultipartBody.Builder()).addBinaryPart("file", fileName: "a.txt", data: Data("content".utf8)).build()
            }
        }

        @Test(arguments: [
            (Upload(method: "PUT", accept: "application/zip"), "PUT", "application/zip"),
            (Upload(method: "PATCH"), "PATCH", "application/json"),
            (Upload(accept: "*/*"), "POST", "application/json"),
            (Upload(), "POST", "application/json")
        ])
        private func `multipart keeps the method and accept header of the request`(upload: Upload, method: String, accept: String) async throws {
            let received = Mutex<[LoopbackRequest]>([])
            let server = try LoopbackServer.start { request, connection in
                received.withLock { $0.append(request) }
                try connection.respond(status: 200)
            }
            defer { server.stop() }

            let _: ApiResponse = try await client(server).postMultipart(request: upload, validStatusCode: [200])

            let request = try #require(received.withLock { $0 }.first)
            #expect(request.method == method)
            #expect(request.header("Accept") == accept)
            #expect(request.header("Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
        }

        @Test func `uploads a file without decoding the response`() async throws {
            let received = Mutex<[LoopbackRequest]>([])
            let server = try LoopbackServer.start { request, connection in
                received.withLock { $0.append(request) }
                try connection.respond(status: 200, body: Data([0, 1, 255]))
            }
            defer { server.stop() }
            let file = FileManager.default.temporaryDirectory.appending(path: "roundtrip-raw-upload-\(UUID())")
            try Data("content".utf8).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            let progress = Progress(totalUnitCount: 1)

            let response: ApiResponse = try await client(server).upload(
                request: Upload(method: "PUT"),
                fileUrl: file,
                progress: progress,
                validStatusCode: [200]
            )

            #expect(response.data == Data([0, 1, 255]))
            let request = try #require(received.withLock { $0 }.first)
            #expect(request.method == "PUT")
            #expect(request.body == Data("content".utf8))
        }

        // MARK: Server-sent events

        @Test func `streams server sent events`() async throws {
            let received = Mutex<LoopbackRequest?>(nil)
            let server = try LoopbackServer.start { request, connection in
                received.withLock { $0 = request }
                try connection.writeHead(status: 200, headers: ["Content-Type": "text/event-stream", "Connection": "close"])
                try connection.write(Data("id: 1\nevent: upd".utf8))
                Thread.sleep(forTimeInterval: 0.05)
                try connection.write(Data("ate\ndata: {\"a\":1}\n\n".utf8))
                Thread.sleep(forTimeInterval: 0.05)
                try connection.write(Data("data: done\n\n".utf8))
            }
            defer { server.stop() }

            // Releasing the client invalidates its session, which closes the stream on Apple platforms.
            let client = client(server)
            defer { withExtendedLifetime(client) {} }
            let events = try await client.serverSentEvents(request: LoopbackRequestSpec(path: "/events"), validStatusCode: [200])
            var collected: [ServerSentEvent] = []
            for try await event in events {
                collected.append(event)
            }

            #expect(collected == [
                ServerSentEvent(event: "update", data: #"{"a":1}"#, id: "1"),
                ServerSentEvent(data: "done", id: "1")
            ])
            #expect(received.withLock { $0?.header("Accept") } == "text/event-stream")
        }

        @Test func `delivers events before stream ends and cancelling closes connection`() async throws {
            let (closed, closedContinuation) = AsyncStream<Void>.makeStream()
            let server = try LoopbackServer.start { _, connection in
                try connection.writeHead(status: 200, headers: ["Content-Type": "text/event-stream"])
                try connection.write(Data("data: first\n\n".utf8))
                connection.waitForClose()
                closedContinuation.yield()
            }
            defer { server.stop() }
            // Releasing the client invalidates its session, which closes the stream on Apple platforms.
            let client = client(server)
            defer { withExtendedLifetime(client) {} }
            let events = try await client.serverSentEvents(request: LoopbackRequestSpec(path: "/events"), validStatusCode: [200])
            let (delivered, deliveredContinuation) = AsyncStream<ServerSentEvent>.makeStream()

            let consumer = Task {
                for try await event in events {
                    deliveredContinuation.yield(event)
                }
            }
            for await event in delivered {
                #expect(event == ServerSentEvent(data: "first"))
                break
            }
            consumer.cancel()

            for await _ in closed {
                break
            }
            await #expect(throws: (any Error).self) {
                try await consumer.value
            }
        }

        @Test func `rejects event stream status with body`() async throws {
            let server = try LoopbackServer.start { _, connection in
                try connection.respond(status: 401, body: Data("denied".utf8))
            }
            defer { server.stop() }

            await #expect {
                _ = try await client(server).serverSentEvents(request: LoopbackRequestSpec(path: "/events"), validStatusCode: [200])
            } throws: { error in
                guard case let .invalidStatusCode(code, response) = error as? ApiError else {
                    return false
                }
                return code == 401 && response?.data == Data("denied".utf8)
            }
        }

        @Test func `a resumed stream reaches the server despite caching headers`() async throws {
            let lastEventIDs = Mutex<[String?]>([])
            let server = try LoopbackServer.start { request, connection in
                lastEventIDs.withLock { $0.append(request.header("Last-Event-ID")) }
                try connection.respond(
                    status: 200,
                    headers: ["Content-Type": "text/event-stream", "Cache-Control": "max-age=600"],
                    body: Data("data: one\n\n".utf8)
                )
            }
            defer { server.stop() }
            let client = client(server)

            for id in ["1", "2", "3"] {
                let request = LoopbackRequestSpec(path: "/events", headers: ["Last-Event-ID": id])
                for try await _ in try await client.serverSentEvents(request: request, validStatusCode: [200]) {}
            }

            #expect(lastEventIDs.withLock(\.self) == ["1", "2", "3"])
        }

        // MARK: WebSocket

        /// A chat exchange as a generated message channel runs it: JSON text frames both ways, then
        /// a close frame whose code and reason end the channel.
        @Test func `exchanges messages until server closes`() async throws {
            let server = try LoopbackServer.start { request, connection in
                try connection.acceptWebSocket(request)
                try connection.writeText(#"{"type":"welcome"}"#)
                while let frame = try connection.readFrame() {
                    switch frame.opcode {
                        case .text:
                            let text = String(bytes: frame.payload, encoding: .utf8) ?? ""
                            if text == #"{"type":"leave"}"# {
                                try connection.writeClose(code: 1011, reason: "bye")
                            } else {
                                try connection.writeText(#"{"type":"echo","data":\#(text)}"#)
                            }
                        case .binary:
                            try connection.writeFrame(.binary, payload: frame.payload)
                        case .close:
                            try connection.writeFrame(.close, payload: frame.payload)
                            return
                        default:
                            break
                    }
                }
            }
            defer { server.stop() }

            // Releasing the client invalidates its session, which closes the stream on Apple platforms.
            let client = client(server)
            defer { withExtendedLifetime(client) {} }
            let socket = try await client.webSocket(request: LoopbackRequestSpec(path: "/chat", scheme: "ws"))
            var iterator = socket.makeAsyncIterator()
            #expect(try await iterator.next() == .text(#"{"type":"welcome"}"#))

            try await socket.send(.text(#"{"type":"say"}"#))
            #expect(try await iterator.next() == .text(#"{"type":"echo","data":{"type":"say"}}"#))

            try await socket.send(.data(Data([1, 2, 3])))
            #expect(try await iterator.next() == .data(Data([1, 2, 3])))

            try await socket.send(.text(#"{"type":"leave"}"#))
            #expect(try await iterator.next() == nil)
            #expect(socket.closeCode == .internalServerError)
            #expect(socket.closeReason == Data("bye".utf8))
        }

        @Test func `delivers large message whole`() async throws {
            let message = String(repeating: "a", count: 64 * 1024)
            let server = try LoopbackServer.start { request, connection in
                try connection.acceptWebSocket(request)
                try connection.writeText(message)
                try connection.writeText("end")
                connection.waitForClose()
            }
            defer { server.stop() }

            // Releasing the client invalidates its session, which closes the stream on Apple platforms.
            let client = client(server)
            defer { withExtendedLifetime(client) {} }
            let socket = try await client.webSocket(request: LoopbackRequestSpec(path: "/chat", scheme: "ws"))
            defer { socket.close() }
            // The lengths of the text messages before "end", so that a failure does not print 64 KiB.
            var lengths: [Int] = []
            for try await next in socket {
                guard case let .text(text) = next, text != "end" else {
                    break
                }
                lengths.append(text.utf8.count)
            }

            #expect(lengths == [message.utf8.count])
        }

        @Test func `client close sends code and reason`() async throws {
            // The close frame the server receives, or `nil` when the connection ends without one.
            let (closeFrames, closeContinuation) = AsyncStream<LoopbackConnection.Frame?>.makeStream()
            let server = try LoopbackServer.start { request, connection in
                try connection.acceptWebSocket(request)
                defer { closeContinuation.yield(nil) }
                while let frame = try connection.readFrame() {
                    if frame.opcode == .close {
                        closeContinuation.yield(frame)
                        try connection.writeFrame(.close, payload: frame.payload)
                        return
                    }
                }
            }
            defer { server.stop() }

            // Releasing the client invalidates its session, which closes the stream on Apple platforms.
            let client = client(server)
            defer { withExtendedLifetime(client) {} }
            let socket = try await client.webSocket(request: LoopbackRequestSpec(path: "/chat", scheme: "ws"))
            socket.close(code: .unsupportedData, reason: Data("binary".utf8))

            var iterator = closeFrames.makeAsyncIterator()
            let frame = await iterator.next() ?? nil
            #if canImport(FoundationNetworking)
                #expect(frame != nil)
            #else
                // `URLSessionWebSocketTask` sometimes ends the connection without sending the close
                // frame, often on GitHub-hosted runners. RoundTrip's WebSockets article documents it.
                withKnownIssue("URLSession ended the connection without sending the close frame", isIntermittent: true) {
                    #expect(frame != nil)
                }
            #endif
            if let frame {
                #expect(frame.closeCode == UInt16(URLSessionWebSocketTask.CloseCode.unsupportedData.rawValue))
                #expect(frame.payload.dropFirst(2) == Data("binary".utf8))
            }
        }

        @Test func `rejected web socket handshake throws status`() async throws {
            let server = try LoopbackServer.start { _, connection in
                try connection.respond(status: 401, headers: ["X-Request-ID": "request-1"])
            }
            defer { server.stop() }

            await #expect {
                _ = try await client(server).webSocket(request: LoopbackRequestSpec(path: "/chat", scheme: "ws"))
            } throws: { error in
                guard case let .invalidStatusCode(code, response) = error as? ApiError else {
                    return false
                }
                return code == 401 && response?.headers["X-Request-ID"] as? String == "request-1"
            }
        }

        // MARK: Support

        private func client(
            _ server: LoopbackServer,
            service: any NetworkServiceProtocol? = nil,
            headers: [String: String] = [:]
        ) -> RestClient {
            let service = service ?? NetworkService(configuration: .ephemeral)
            #if canImport(Combine)
                return RestClient(
                    baseURLProvider: LoopbackBaseURL(baseURL: server.url("/api")),
                    apiKeyProvider: NoApiKey(),
                    service: service,
                    headerProvider: StaticHeaders(headers: headers),
                    errorSubject: PassthroughSubject<ApiError, Never>()
                )
            #else
                return RestClient(
                    baseURLProvider: LoopbackBaseURL(baseURL: server.url("/api")),
                    apiKeyProvider: NoApiKey(),
                    service: service,
                    headerProvider: StaticHeaders(headers: headers)
                )
            #endif
        }
    }

    private struct LoopbackRequestSpec: URLRequestConvertible {
        var method = "GET"
        var path: String
        var scheme: String?
        var headers: [String: String] = [:]
        var body: Data?

        func buildRequest(baseUrl: URL?, encoder _: JSONEncoder) throws -> URLRequest {
            guard let baseUrl, var components = URLComponents(url: baseUrl, resolvingAgainstBaseURL: false) else {
                throw ApiError.invalidURL
            }
            components.path += path
            if let scheme {
                components.scheme = scheme
            }
            guard let url = components.url else {
                throw ApiError.invalidURL
            }
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.httpBody = body
            for (name, value) in headers {
                request.setValue(value, forHTTPHeaderField: name)
            }
            return request
        }
    }

    private struct LoopbackBaseURL: BaseURLProvider {
        let baseURL: URL?
    }

    private struct NoApiKey: ApiKeyProvider {
        let apiKey: String? = nil
    }

    private struct StaticHeaders: DefaultHttpHeaderProvider {
        let headers: [String: String]

        func provideDefaultHeaders() -> [String: String] {
            headers
        }
    }

    private final class FreshTokenRefresher: AccessTokenRefresher {
        func refreshAccessToken(after _: String, execute _: @escaping NetworkRequestExecutor) async throws -> String? {
            "fresh"
        }
    }
#endif
