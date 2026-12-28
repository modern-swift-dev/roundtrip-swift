// watchOS restricts listening sockets, so these loopback tests run on the other platforms.
#if !os(watchOS)
    import Foundation
    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif
    import LoopbackTestSupport
    @testable import RoundTrip
    import Synchronization
    import Testing

    @Suite(.serialized, .timeLimit(.minutes(1))) struct WebSocketConnectionTests {

        @Test func `echoes text and binary messages`() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)
            defer { socket.close() }

            try await socket.send(.text("hello"))
            try await socket.send(.data(Data([1, 2, 3])))

            var iterator = socket.makeAsyncIterator()
            #expect(try await iterator.next() == .text("hello"))
            #expect(try await iterator.next() == .data(Data([1, 2, 3])))
        }

        @Test func `sends while another task receives`() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)
            defer { socket.close() }

            let receiver = Task { () -> [WebSocketConnection.Message] in
                var received: [WebSocketConnection.Message] = []
                for try await message in socket {
                    received.append(message)
                    if received.count == 3 {
                        break
                    }
                }
                return received
            }
            for index in 1 ... 3 {
                try await socket.send(.text("\(index)"))
            }

            #expect(try await receiver.value == [.text("1"), .text("2"), .text("3")])
        }

        @Test func `sends request headers in handshake`() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let request = try #require(URLRequestBuilder(url: server.url)).addHeader("X-Token", value: "secret")

            let socket = try await HttpClient().webSocket(request: request)
            defer { socket.close() }

            #expect(await server.nextHandshakeHeaders().contains { $0.name.lowercased() == "x-token" && $0.value == "secret" })
        }

        @Test func `ping receives pong`() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)
            defer { socket.close() }

            try await socket.ping()
        }

        @Test func `ping without pong times out`() async throws {
            let server = try await WebSocketTestServer.start(.unresponsive)
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)
            defer { socket.close() }

            await #expect {
                try await socket.ping(timeout: .milliseconds(200))
            } throws: { error in
                (error as? URLError)?.code == .timedOut
            }
        }

        /// On Apple platforms `URLSessionWebSocketTask` reads pongs only while something receives.
        @Test func `ping succeeds after an earlier ping was not answered`() async throws {
            let server = try LoopbackServer.start { request, connection in
                try connection.acceptWebSocket(request)
                _ = try connection.readFrame(answersPings: false)
                // An unsolicited pong answers no ping.
                try connection.writeFrame(.pong, payload: Data("unsolicited".utf8))
                while try connection.readFrame() != nil {}
            }
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url("/", scheme: "ws"))
            defer { socket.close() }
            let iterating = Task {
                for try await _ in socket {}
            }
            defer { iterating.cancel() }

            await #expect(throws: URLError.self) {
                try await socket.ping(timeout: .milliseconds(200))
            }
            for _ in 0 ..< 3 {
                try await socket.ping(timeout: .seconds(5))
            }
        }

        @Test func `server waits while nothing receives its messages`() async throws {
            let messageCount = 256
            let written = Mutex(0)
            let server = try LoopbackServer.start { request, connection in
                try connection.acceptWebSocket(request)
                for index in 0 ..< messageCount {
                    try connection.writeFrame(.binary, payload: Data(repeating: UInt8(index), count: 256 * 1024))
                    written.withLock { $0 += 1 }
                }
                try connection.writeClose(code: 1000)
                connection.waitForClose()
            }
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url("/", scheme: "ws"))
            defer { socket.close() }

            // Wait until the server makes no more progress.
            var previous = -1
            while previous != written.withLock({ $0 }) {
                previous = written.withLock { $0 }
                try await Task.sleep(for: .milliseconds(500))
            }
            // The messages the server got rid of fill the client's buffer and the sockets' buffers.
            #expect(previous < messageCount / 2)

            var received: [UInt8?] = []
            for try await case let .data(data) in socket {
                received.append(data.count == 256 * 1024 ? data.first : nil)
            }
            #expect(received == (0 ..< messageCount).map { UInt8($0) })
        }

        #if os(Linux)
            /// `URLSessionWebSocketTask` does not always send its close frame.
            @Test func `closing with unread messages notifies server`() async throws {
                let (closeCodes, continuation) = AsyncStream<UInt16?>.makeStream()
                let server = try LoopbackServer.start { request, connection in
                    try connection.acceptWebSocket(request)
                    for _ in 0 ..< 64 {
                        try connection.writeFrame(.binary, payload: Data(count: 512 * 1024))
                    }
                    try continuation.yield(connection.readFrame()?.closeCode)
                }
                defer { server.stop() }
                let socket = try await HttpClient().webSocket(request: server.url("/", scheme: "ws"))
                try await Task.sleep(for: .milliseconds(300))

                socket.close()

                var iterator = closeCodes.makeAsyncIterator()
                #expect(await iterator.next() == 1000)
            }
        #endif

        @Test func `cancelling ping throws cancellation error`() async throws {
            let server = try await WebSocketTestServer.start(.unresponsive)
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)
            defer { socket.close() }

            let pinging = Task {
                try await socket.ping(timeout: .seconds(30))
            }
            pinging.cancel()

            await #expect(throws: CancellationError.self) {
                try await pinging.value
            }
        }

        @Test func `server close ends iteration`() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)

            try await socket.send(.text(WebSocketTestServer.closeCommand))
            for try await _ in socket {}

            #if os(Linux)
                // Linux's `URLSessionWebSocketTask.CloseCode` is a closed enum without application codes.
                withKnownIssue("Linux reports a close code that CloseCode does not name as unsupportedData") {
                    #expect(socket.closeCode?.rawValue == Int(WebSocketTestServer.serverCloseCode))
                }
                #expect(socket.closeCode == .unsupportedData)
            #else
                #expect(socket.closeCode?.rawValue == Int(WebSocketTestServer.serverCloseCode))
            #endif
        }

        @Test func `delivers every message sent before server close`() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)
            let count = 50

            try await socket.send(.text(WebSocketTestServer.burstCommand(count: count)))
            // Let the messages and the close frame reach the client before iteration starts.
            try await Task.sleep(for: .milliseconds(200))
            var received: [WebSocketConnection.Message] = []
            for try await message in socket {
                received.append(message)
            }

            #expect(received == (1 ... count).map { .text("\($0)") })
            #expect(socket.closeCode == .normalClosure)
        }

        /// The end of the connection can reach the client together with the handshake response.
        @Test func `delivers messages and close code when server closes right after accepting`() async throws {
            let server = try LoopbackServer.start { request, connection in
                try connection.acceptWebSocket(request, greeting: "1")
                try connection.writeText("2")
                try connection.writeClose(code: 1008, reason: "rejected")
            }
            defer { server.stop() }

            for _ in 0 ..< 100 {
                let socket = try await HttpClient().webSocket(request: server.url("/", scheme: "ws"))
                var received: [WebSocketConnection.Message] = []
                for try await message in socket {
                    received.append(message)
                }

                #expect(received == [.text("1"), .text("2")])
                #expect(socket.closeCode == .policyViolation)
                #expect(socket.closeReason == Data("rejected".utf8))
                await expectSendingFails(on: socket)
            }
        }

        @Test func `iteration throws when server drops connection right after accepting`() async throws {
            let server = try LoopbackServer.start { request, connection in
                try connection.acceptWebSocket(request, greeting: "1")
            }
            defer { server.stop() }

            for _ in 0 ..< 100 {
                let socket = try await HttpClient().webSocket(request: server.url("/", scheme: "ws"))
                var received: [WebSocketConnection.Message] = []
                await #expect(throws: (any Error).self) {
                    for try await message in socket {
                        received.append(message)
                    }
                }

                #expect(received == [.text("1")])
                #expect(socket.closeCode == nil)
                await expectSendingFails(on: socket)
            }
        }

        @Test func `server close exposes code and reason`() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)

            try await socket.send(.text(WebSocketTestServer.closeCommand(code: .internalServerError, reason: "invalid message")))
            for try await _ in socket {}

            #expect(socket.closeCode == .internalServerError)
            #expect(socket.closeReason == Data("invalid message".utf8))
        }

        /// Service restart, try again later and bad gateway, which `URLSession` does not know.
        @Test(arguments: [1012, 1013, 1014] as [UInt16], ["", "later"])
        func `server close exposes newer codes and reason`(code: UInt16, reason: String) async throws {
            let server = try LoopbackServer.start { request, connection in
                try connection.acceptWebSocket(request)
                try connection.writeClose(code: code, reason: reason)
                connection.waitForClose()
            }
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url("/", scheme: "ws"))

            for try await _ in socket {}

            #if os(Linux)
                #expect(socket.closeCode == .unsupportedData)
            #else
                #expect(socket.closeCode?.rawValue == Int(code))
            #endif
            #expect(socket.closeReason == (reason.isEmpty ? nil : Data(reason.utf8)))
        }

        @Test func `client close exposes code and reason when iteration ends`() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }

            for _ in 0 ..< 20 {
                let socket = try await HttpClient().webSocket(request: server.url)

                socket.close(code: .policyViolation, reason: Data("rejected".utf8))
                for try await _ in socket {}

                #expect(socket.closeCode == .policyViolation)
                #expect(socket.closeReason == Data("rejected".utf8))
            }
        }

        @Test func `client close keeps server code`() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)
            try await socket.send(.text(WebSocketTestServer.closeCommand(code: .internalServerError, reason: "failed")))
            for try await _ in socket {}

            socket.close()

            #expect(socket.closeCode == .internalServerError)
            #expect(socket.closeReason == Data("failed".utf8))
        }

        @Test func `client close after lost connection exposes no code`() async throws {
            let server = try LoopbackServer.start { request, connection in
                try connection.acceptWebSocket(request)
                _ = try connection.readFrame()
            }
            defer { server.stop() }

            for _ in 0 ..< 20 {
                let socket = try await HttpClient().webSocket(request: server.url("/", scheme: "ws"))
                try await socket.send(.text("drop"))
                await #expect(throws: (any Error).self) {
                    for try await _ in socket {}
                }

                socket.close()

                #expect(socket.closeCode == nil)
            }
        }

        @Test(arguments: [URLSessionWebSocketTask.CloseCode.noStatusReceived, .abnormalClosure, .tlsHandshakeFailure])
        func `reserved close code is not sent`(code: URLSessionWebSocketTask.CloseCode) async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)

            socket.close(code: code, reason: Data("reason".utf8))

            // A missing frame is the known issue that `expectClose` describes.
            if let close = await server.nextClose() {
                #expect(close.code == nil)
                #expect(close.reason == nil)
            }
            #expect(socket.closeCode == .noStatusReceived)
            #expect(socket.closeReason == nil)
        }

        @Test func `cancelling blocked send closes connection`() async throws {
            let resumesReading = DispatchSemaphore(value: 0)
            let (ends, endsContinuation) = AsyncStream<Void>.makeStream()
            let server = try LoopbackServer.start { request, connection in
                try connection.acceptWebSocket(request)
                resumesReading.wait()
                while let frame = try? connection.readFrame(), frame.opcode != .close {}
                endsContinuation.yield()
            }
            defer {
                resumesReading.signal()
                server.stop()
            }
            let socket = try await HttpClient().webSocket(request: server.url("/", scheme: "ws"))
            let sending = try await blockedSend(on: socket)

            sending.cancel()

            await #expect {
                try await sending.value
            } throws: { error in
                (error as? URLError)?.code == .cancelled
            }
            for try await _ in socket {}
            #expect(socket.closeCode == .goingAway)
            resumesReading.signal()
            for await _ in ends {
                break
            }
        }

        @Test func `handshake is GET without body`() async throws {
            let (requests, continuation) = AsyncStream<LoopbackRequest>.makeStream()
            let server = try LoopbackServer.start { request, connection in
                continuation.yield(request)
                try connection.acceptWebSocket(request)
                connection.waitForClose()
            }
            defer { server.stop() }
            var request = URLRequest(url: server.url("/", scheme: "ws"))
            request.httpMethod = "POST"
            request.httpBody = Data("body".utf8)
            request.setValue("4", forHTTPHeaderField: "Content-Length")

            let socket = try await HttpClient().webSocket(request: request)
            defer { socket.close() }

            var iterator = requests.makeAsyncIterator()
            let received = try #require(await iterator.next())
            #expect(received.method == "GET")
            #expect(received.body.isEmpty)
            #expect(received.header("Content-Length") == nil)
        }

        @Test(arguments: [
            URLSessionWebSocketTask.CloseCode.unsupportedData,
            .invalidFramePayloadData
        ])
        func `client close sends code and reason`(code: URLSessionWebSocketTask.CloseCode) async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)

            socket.close(code: code, reason: Data("rejected".utf8))

            await expectClose(from: server, code: code, reason: Data("rejected".utf8))
        }

        @Test func `answers server ping while iterating`() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)
            defer { socket.close() }
            let iteration = Task {
                for try await _ in socket {}
            }
            defer { iteration.cancel() }

            #expect(await server.ping())
        }

        @Test func `answers server ping without iterating`() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)
            defer { socket.close() }

            #expect(await server.ping())
        }

        @Test func `handshake keeps request timeout`() async throws {
            let server = try await WebSocketTestServer.start(.silent)
            defer { server.stop() }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 1

            await #expect {
                _ = try await HttpClient(configuration: configuration).webSocket(request: server.url)
            } throws: { error in
                (error as? URLError)?.code == .timedOut
            }
        }

        @Test func `connection receiving only pings outlives request timeout`() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 1
            let socket = try await HttpClient(configuration: configuration).webSocket(request: server.url)
            defer { socket.close() }
            let iteration = Task { () -> [WebSocketConnection.Message] in
                var received: [WebSocketConnection.Message] = []
                for try await message in socket {
                    received.append(message)
                    if received.count == 1 {
                        break
                    }
                }
                return received
            }

            for _ in 1 ... 6 {
                try await Task.sleep(for: .milliseconds(500))
                #expect(await server.ping())
            }
            try await socket.send(.text("still open"))

            #expect(try await iteration.value == [.text("still open")])
            #expect(socket.closeCode == nil)
        }

        @Test func `receiving message over maximum size throws and closes with message too big`() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)

            try await socket.send(.text(String(repeating: "a", count: 1_048_577)))
            var iterator = socket.makeAsyncIterator()

            await #expect {
                _ = try await iterator.next()
            } throws: { error in
                (error as? POSIXError)?.code == .EMSGSIZE
            }
            await expectClose(from: server, code: .messageTooBig)
        }

        @Test func `client close ends iteration and notifies server`() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)
            let iteration = Task {
                for try await _ in socket {}
            }

            socket.close(code: .normalClosure)

            try await iteration.value
            await expectClose(from: server, code: .normalClosure)
            await #expect(throws: (any Error).self) {
                try await socket.send(.text("late"))
            }
        }

        @Test func `iterating after close ends without server answer`() async throws {
            let server = try await WebSocketTestServer.start(.unresponsive)
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)

            socket.close()

            var iterator = socket.makeAsyncIterator()
            #expect(try await iterator.next() == nil)
        }

        @Test func `cancelling iteration closes connection`() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)
            let (received, receivedContinuation) = AsyncStream<Void>.makeStream()

            let consumer = Task {
                for try await _ in socket {
                    receivedContinuation.yield()
                }
            }
            try await socket.send(.text("first"))
            for await _ in received {
                break
            }
            consumer.cancel()

            await expectClose(from: server, code: .goingAway)
            await #expect(throws: CancellationError.self) {
                try await consumer.value
            }
        }

        @Test func `releasing socket closes connection`() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            var socket: WebSocketConnection? = try await HttpClient().webSocket(request: server.url)
            #expect(socket != nil)

            socket = nil

            await expectClose(from: server, code: .goingAway)
        }

        @Test func `rejected handshake throws status code and response`() async throws {
            let server = try await WebSocketTestServer.start(.reject(status: 403))
            defer { server.stop() }

            await #expect {
                _ = try await HttpClient().webSocket(request: server.url)
            } throws: { error in
                guard case let .invalidStatusCode(code, response) = error as? ApiError else {
                    return false
                }
                return code == 403 && response?.statusCode == 403
            }
        }

        @Test func `cancelling handshake throws`() async throws {
            let server = try await WebSocketTestServer.start(.silent)
            defer { server.stop() }

            let opening = Task {
                try await HttpClient().webSocket(request: server.url)
            }
            await server.waitForConnection()
            opening.cancel()

            await #expect {
                _ = try await opening.value
            } throws: { error in
                (error as? URLError)?.code == .cancelled
            }
        }

        @Test func `opening from cancelled task throws`() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }

            let opening = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await HttpClient().webSocket(request: server.url)
            }

            await #expect {
                _ = try await opening.value
            } throws: { error in
                (error as? URLError)?.code == .cancelled
            }
        }

        #if !os(Linux)
            /// `URLSession` can report a cancelled or failed task before the opening task waits for it.
            @Test(arguments: [URLError.Code.cancelled, .cannotConnectToHost])
            func `handshake that completes before it starts reports the reason`(code: URLError.Code) async throws {
                let session = URLSession(configuration: .ephemeral)
                defer { session.invalidateAndCancel() }
                let task = try session.webSocketTask(with: #require(URL(string: "ws://127.0.0.1/")))
                let handshake = WebSocketHandshake()

                handshake.urlSession(session, task: task, didCompleteWithError: URLError(code))

                await #expect {
                    try await handshake.wait {}
                } throws: { error in
                    (error as? URLError)?.code == code
                }
            }
        #endif

        @Test func `server receives offered subprotocols`() async throws {
            let (offers, continuation) = AsyncStream<String?>.makeStream()
            let server = try LoopbackServer.start { request, connection in
                continuation.yield(request.header("Sec-WebSocket-Protocol"))
                try connection.acceptWebSocket(request, subprotocol: "graphql-ws")
                connection.waitForClose()
            }
            defer { server.stop() }
            var request = URLRequest(url: server.url("/", scheme: "ws"))
            request.setValue("graphql-transport-ws, graphql-ws", forHTTPHeaderField: "Sec-WebSocket-Protocol")

            let socket = try await HttpClient().webSocket(request: request)
            defer { socket.close() }

            var iterator = offers.makeAsyncIterator()
            #expect(await iterator.next() == "graphql-transport-ws, graphql-ws")
        }

        @Test(arguments: ["graphql-ws", nil])
        func `handshake fails when server picks subprotocol that was not offered`(offer: String?) async throws {
            let server = try LoopbackServer.start { request, connection in
                try connection.acceptWebSocket(request, subprotocol: "mqtt")
                connection.waitForClose()
            }
            defer { server.stop() }
            var request = URLRequest(url: server.url("/", scheme: "ws"))
            request.setValue(offer, forHTTPHeaderField: "Sec-WebSocket-Protocol")

            await #expect {
                _ = try await HttpClient().webSocket(request: request)
            } throws: { error in
                (error as? URLError)?.code == .badServerResponse
            }
        }

        @Test func `cancelling while connecting throws promptly`() async throws {
            let stalled = try StalledPort()
            let url = try #require(URL(string: "ws://127.0.0.1:\(stalled.port)/"))
            let opening = Task {
                try await HttpClient().webSocket(request: url)
            }
            // Nothing signals that the client is connecting.
            try await Task.sleep(for: .milliseconds(200))

            let cancelled = ContinuousClock.now
            opening.cancel()

            await #expect {
                _ = try await opening.value
            } throws: { error in
                (error as? URLError)?.code == .cancelled
            }
            #expect(ContinuousClock.now - cancelled < .seconds(5))
        }

        @Test func `connecting keeps request timeout`() async throws {
            let stalled = try StalledPort()
            var request = try URLRequest(url: #require(URL(string: "ws://127.0.0.1:\(stalled.port)/")))
            request.timeoutInterval = 0.5

            await #expect {
                _ = try await HttpClient().webSocket(request: request)
            } throws: { error in
                (error as? URLError)?.code == .timedOut
            }
        }

        /// Timeouts of a request and its session. The server answers after 500 ms.
        @Test(arguments: [(5, 0.1), (0, 0.1), (60, 0)] as [(TimeInterval, TimeInterval)])
        func `handshake outlasts smaller session timeout and has no limit for zero`(request: TimeInterval, session: TimeInterval) async throws {
            let server = try LoopbackServer.start { request, connection in
                Thread.sleep(forTimeInterval: 0.5)
                try connection.acceptWebSocket(request)
                connection.waitForClose()
            }
            defer { server.stop() }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = session
            var urlRequest = URLRequest(url: server.url("/", scheme: "ws"))
            urlRequest.timeoutInterval = request

            let socket = try await HttpClient(configuration: configuration).webSocket(request: urlRequest)
            socket.close()
        }

        #if os(Linux)
            @Test(arguments: [
                (60, 75, 75),
                (60, 30, 30),
                (90, 75, 90),
                (30, 75, 30),
                (0, 75, nil),
                (60, 0, nil)
            ] as [(TimeInterval, TimeInterval, TimeInterval?)])
            func `request timeout applies unless it is the default`(request: TimeInterval, session: TimeInterval, expected: TimeInterval?) throws {
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForRequest = session
                var urlRequest = try URLRequest(url: #require(URL(string: "ws://example.com")))
                urlRequest.timeoutInterval = request

                #expect(NIOWebSocketClient.handshakeTimeout(urlRequest, configuration: configuration) == expected)
            }

            /// The host is used for DNS and SNI.
            @Test(arguments: [
                ("ws://bücher.test/", "xn--bcher-kva.test", "xn--bcher-kva.test"),
                ("ws://xn--bcher-kva.test:8080/", "xn--bcher-kva.test", "xn--bcher-kva.test:8080"),
                ("ws://[::1]:8080/", "::1", "[::1]:8080"),
                ("wss://example.com:443/", "example.com", "example.com")
            ])
            func `endpoint uses encoded host`(url: String, host: String, hostHeader: String) throws {
                let endpoint = try WebSocketEndpoint(URLRequest(url: #require(URL(string: url))))

                #expect(endpoint.host == host)
                #expect(endpoint.hostHeader == hostHeader)
            }
        #endif

        /// Each case is what the server sends between a valid message and another one.
        @Test(arguments: [
            ("invalid UTF-8", [0x81, 0x02, 0xC3, 0x28], .invalidFramePayloadData),
            ("invalid UTF-8 in fragments", [0x01, 0x01, 0xC3, 0x80, 0x01, 0x28], .invalidFramePayloadData),
            ("masked frame", [0x81, 0x81, 1, 2, 3, 4, 0x60], .protocolError),
            ("first reserved bit", [0xC1, 0x01, 0x61], .protocolError),
            ("second reserved bit", [0xA1, 0x01, 0x61], .protocolError),
            ("third reserved bit in a ping", [0x99, 0x00], .protocolError),
            ("reserved data opcode", [0x83, 0x00], .protocolError),
            ("reserved control opcode", [0x8B, 0x00], .protocolError),
            ("stray continuation", [0x80, 0x01, 0x61], .protocolError),
            ("stray continuation that is not final", [0x00, 0x01, 0x61], .protocolError),
            ("message inside a fragmented message", [0x01, 0x01, 0x61, 0x81, 0x01, 0x62], .protocolError)
        ] as [(String, [UInt8], URLSessionWebSocketTask.CloseCode)])
        func `invalid frame closes connection`(name _: String, frame: [UInt8], code: URLSessionWebSocketTask.CloseCode) async throws {
            let (closes, continuation) = AsyncStream<UInt16?>.makeStream()
            let server = try LoopbackServer.start { request, connection in
                try connection.acceptWebSocket(request, greeting: "valid")
                try connection.write(Data(frame + [0x81, 0x04] + Array("late".utf8)))
                try continuation.yield(connection.readFrame()?.closeCode)
            }
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url("/", scheme: "ws"))

            var received: [WebSocketConnection.Message] = []
            await #expect(throws: (any Error).self) {
                for try await message in socket {
                    received.append(message)
                }
            }

            #expect(received == [.text("valid")])
            var iterator = closes.makeAsyncIterator()
            let sent = await iterator.next().flatMap(\.self)
            #if os(Linux)
                #expect(sent.map(Int.init) == code.rawValue)
            #else
                // `URLSessionWebSocketTask` does not always send its close frame, and uses 1002 for invalid UTF-8 too.
                #expect(sent == nil || sent == 1002)
            #endif
            await expectSendingFails(on: socket)
        }

        @Test func `receives fragmented messages with pings between fragments`() async throws {
            let (pongs, continuation) = AsyncStream<Data?>.makeStream()
            let server = try LoopbackServer.start { request, connection in
                try connection.acceptWebSocket(request)
                // "é" is split between the fragments.
                try connection.write(Data([0x01, 0x02, 0x68, 0xC3]))
                try connection.writeFrame(.ping, payload: Data("1".utf8))
                try connection.write(Data([0x00, 0x00, 0x00, 0x01, 0xA9]))
                try connection.writeFrame(.ping, payload: Data("2".utf8))
                try connection.write(Data([0x80, 0x01, 0x21]))
                try connection.write(Data([0x02, 0x01, 0x01, 0x80, 0x01, 0x02]))
                try continuation.yield(connection.readFrame()?.payload)
                try continuation.yield(connection.readFrame()?.payload)
                connection.waitForClose()
            }
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url("/", scheme: "ws"))
            defer { socket.close() }

            var iterator = socket.makeAsyncIterator()
            #expect(try await iterator.next() == .text("hé!"))
            #expect(try await iterator.next() == .data(Data([1, 2])))
            var answers = pongs.makeAsyncIterator()
            #expect(await answers.next() == Data("1".utf8))
            #expect(await answers.next() == Data("2".utf8))
        }

        #if os(Linux)
            @Test func `limits number of fragments in message`() async throws {
                let (closes, continuation) = AsyncStream<UInt16?>.makeStream()
                let server = try LoopbackServer.start { request, connection in
                    let fragments = Data([0x01, 0x00] + (1 ..< 16383).flatMap { _ in [0x00, 0x00] as [UInt8] })
                    try connection.acceptWebSocket(request)
                    try connection.write(fragments + Data([0x80, 0x01, 0x61]))
                    try connection.write(fragments + Data([0x00, 0x00, 0x80, 0x01, 0x61]))
                    try continuation.yield(connection.readFrame()?.closeCode)
                }
                defer { server.stop() }
                let socket = try await HttpClient().webSocket(request: server.url("/", scheme: "ws"))

                var iterator = socket.makeAsyncIterator()
                #expect(try await iterator.next() == .text("a"))
                await #expect {
                    _ = try await iterator.next()
                } throws: { error in
                    (error as? POSIXError)?.code == .EMSGSIZE
                }
                var codes = closes.makeAsyncIterator()
                #expect(await codes.next() == 1009)
            }
        #endif

        @Test func `blocked send ends after server close`() async throws {
            let (closes, isDone) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
            let server = try LoopbackServer.start { request, connection in
                try connection.acceptWebSocket(request)
                closes.wait()
                try connection.writeClose(code: 1001)
                // Keep the connection open without reading from it.
                isDone.wait()
            }
            defer {
                closes.signal()
                isDone.signal()
                server.stop()
            }
            let socket = try await HttpClient().webSocket(request: server.url("/", scheme: "ws"))
            let sending = try await blockedSend(on: socket)

            let closed = ContinuousClock.now
            closes.signal()
            for try await _ in socket {}

            #expect(socket.closeCode == .goingAway)
            await #expect(throws: (any Error).self) {
                try await sending.value
            }
            #expect(ContinuousClock.now - closed < .seconds(10))
        }

        /// Sends until the server, which does not read, blocks the sending task.
        private func blockedSend(on socket: WebSocketConnection) async throws -> Task<Void, any Error> {
            let sent = Mutex(0)
            let sending = Task {
                while true {
                    try await socket.send(.data(Data(count: 1 << 20)))
                    sent.withLock { $0 += 1 }
                }
            }
            // Wait until sending makes no more progress.
            var previous = -1
            while previous != sent.withLock({ $0 }) {
                previous = sent.withLock { $0 }
                try await Task.sleep(for: .milliseconds(300))
            }
            return sending
        }

        /// Expects a message and a ping to fail on a connection that ended, before the ping's timeout.
        private func expectSendingFails(on socket: WebSocketConnection, sourceLocation: SourceLocation = #_sourceLocation) async {
            await #expect(throws: (any Error).self, sourceLocation: sourceLocation) {
                try await socket.send(.text("late"))
            }
            await #expect(sourceLocation: sourceLocation) {
                try await socket.ping()
            } throws: { error in
                (error as? URLError)?.code != .timedOut
            }
        }

        /// Expects the server to receive a client close frame with a code, and a reason when one is given.
        ///
        /// On Apple platforms, `URLSessionWebSocketTask` sometimes ends the connection without sending
        /// the close frame passed to `cancel(with:reason:)`. It happens rarely on a developer machine
        /// and for most connections on GitHub-hosted runners, so a missing frame is a known
        /// intermittent issue there. A frame with the wrong code or reason still fails.
        private func expectClose(
            from server: WebSocketTestServer,
            code: URLSessionWebSocketTask.CloseCode,
            reason: Data? = nil,
            sourceLocation: SourceLocation = #_sourceLocation
        ) async {
            let close = await server.nextClose()
            #if os(Linux)
                #expect(close != nil, sourceLocation: sourceLocation)
            #else
                withKnownIssue("URLSession ended the connection without sending the close frame", isIntermittent: true) {
                    #expect(close != nil, sourceLocation: sourceLocation)
                }
            #endif
            guard let close else {
                return
            }
            #expect(close.code.map(Int.init) == code.rawValue, sourceLocation: sourceLocation)
            if let reason {
                #expect(close.reason == reason, sourceLocation: sourceLocation)
            }
        }
    }

    /// A loopback server for WebSocket connection tests.
    ///
    /// In ``Mode/echo`` it echoes each message. A text message equal to ``closeCommand`` makes it
    /// close the connection with ``serverCloseCode``. ``closeCommand(code:reason:)`` makes it close
    /// with that code and reason, and ``burstCommand(count:)`` makes it send the messages `1`
    /// through `count` and close with `normalClosure` right away.
    ///
    /// Thread Safety: each connection runs on its own server thread, and the streams it reports to
    /// are safe to use from any thread.
    private final class WebSocketTestServer: Sendable {
        static let closeCommand = "close-please"
        static let serverCloseCode: UInt16 = 4000
        private static let closeCommandPrefix = "close:"
        private static let burstCommandPrefix = "burst:"

        static func closeCommand(code: URLSessionWebSocketTask.CloseCode, reason: String) -> String {
            "\(closeCommandPrefix)\(code.rawValue):\(reason)"
        }

        static func burstCommand(count: Int) -> String {
            "\(burstCommandPrefix)\(count)"
        }

        enum Mode {
            /// Accept the WebSocket handshake and echo messages.
            case echo

            /// Answer the handshake with a plain HTTP status.
            case reject(status: Int)

            /// Hold the connection open without answering the handshake.
            case silent

            /// Accept the handshake, then ignore every frame, including close frames.
            case unresponsive
        }

        struct Header: Sendable {
            let name: String
            let value: String
        }

        struct Close: Sendable {
            let code: UInt16?
            let reason: Data?
        }

        private let server: LoopbackServer
        private let events = Events()

        var url: URL {
            server.url("/socket", scheme: "ws")
        }

        /// What the connection handlers report, and the latest WebSocket connection.
        private final class Events: Sendable {
            let connection = Mutex<LoopbackConnection?>(nil)
            let (handshakes, handshakesContinuation) = AsyncStream<[Header]>.makeStream()
            /// Close frames the server receives, or `nil` for a connection that ends without one.
            let (closes, closesContinuation) = AsyncStream<Close?>.makeStream()
            let (connected, connectedContinuation) = AsyncStream<Void>.makeStream()
            let (pongs, pongsContinuation) = AsyncStream<Void>.makeStream()

            func finish() {
                handshakesContinuation.finish()
                closesContinuation.finish()
                connectedContinuation.finish()
                pongsContinuation.finish()
            }
        }

        static func start(_ mode: Mode = .echo) async throws -> WebSocketTestServer {
            try WebSocketTestServer(mode: mode)
        }

        private init(mode: Mode) throws {
            let events = events
            server = try LoopbackServer.start { request, connection in
                events.connectedContinuation.yield()
                switch mode {
                    case .echo:
                        events.handshakesContinuation.yield(request.headers.map { Header(name: $0.key, value: $0.value) })
                        try connection.acceptWebSocket(request)
                        events.connection.withLock { $0 = connection }
                        Self.echo(on: connection, events: events)
                    case let .reject(status):
                        try connection.respond(status: status)
                    case .silent:
                        connection.waitForClose()
                    case .unresponsive:
                        try connection.acceptWebSocket(request)
                        events.connection.withLock { $0 = connection }
                        connection.waitForClose()
                }
            }
        }

        func stop() {
            server.stop()
            events.finish()
        }

        /// Waits for the request headers of the next accepted handshake.
        func nextHandshakeHeaders() async -> [Header] {
            for await headers in events.handshakes {
                return headers
            }
            return []
        }

        /// Waits for the next close frame the server receives.
        /// - returns: The close frame, or `nil` when the connection ends without one
        func nextClose() async -> Close? {
            for await close in events.closes {
                return close
            }
            return nil
        }

        /// Sends a ping on the latest connection and waits for its pong.
        /// - returns: `true` when the pong arrives within five seconds
        func ping() async -> Bool {
            guard let connection = events.connection.withLock({ $0 }), (try? connection.writeFrame(.ping, payload: Data())) != nil else {
                return false
            }
            return await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    for await _ in self.events.pongs {
                        return true
                    }
                    return false
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(5))
                    return false
                }
                let answered = await group.next() ?? false
                group.cancelAll()
                return answered
            }
        }

        /// Waits until a client connects.
        func waitForConnection() async {
            for await _ in events.connected {
                return
            }
        }

        /// Echoes messages and runs commands until the connection closes.
        private static func echo(on connection: LoopbackConnection, events: Events) {
            while true {
                guard let frame = try? connection.readFrame() else {
                    // The connection ended without a close frame.
                    events.closesContinuation.yield(nil)
                    return
                }

                switch frame.opcode {
                    case .close:
                        events.closesContinuation.yield(Close(code: frame.closeCode, reason: frame.payload.count > 2 ? frame.payload.dropFirst(2) : nil))
                        try? connection.writeFrame(.close, payload: frame.payload.prefix(2))
                        return
                    case .pong:
                        events.pongsContinuation.yield()
                    case .text where perform(String(bytes: frame.payload, encoding: .utf8) ?? "", on: connection):
                        return
                    case .text,
                         .binary:
                        // The client may close before reading a message it cannot take.
                        try? connection.writeFrame(frame.opcode, payload: frame.payload)
                    case .ping:
                        break
                }
            }
        }

        /// Performs a close or burst command.
        /// - returns: `true` when the text was such a command, which closes the connection
        private static func perform(_ text: String, on connection: LoopbackConnection) -> Bool {
            if text == closeCommand {
                close(code: serverCloseCode, reason: "", on: connection)
                return true
            }
            if text.hasPrefix(closeCommandPrefix) {
                let arguments = text.dropFirst(closeCommandPrefix.count).split(separator: ":", maxSplits: 1)
                let code = arguments.first.flatMap { UInt16($0) } ?? 1000
                close(code: code, reason: arguments.dropFirst().first.map(String.init) ?? "", on: connection)
                return true
            }
            if text.hasPrefix(burstCommandPrefix) {
                let count = Int(text.dropFirst(burstCommandPrefix.count)) ?? 0
                for index in 1 ... max(count, 1) {
                    try? connection.writeText("\(index)")
                }
                close(code: 1000, reason: "", on: connection)
                return true
            }
            return false
        }

        /// Sends a close frame and waits for the client's answer.
        private static func close(code: UInt16, reason: String, on connection: LoopbackConnection) {
            guard (try? connection.writeClose(code: code, reason: reason)) != nil else {
                return
            }
            while let frame = try? connection.readFrame(), frame.opcode != .close {}
        }
    }

#endif
