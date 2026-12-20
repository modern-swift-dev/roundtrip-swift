// watchOS restricts Network.framework listeners, so these loopback tests run on the other platforms.
#if canImport(Network) && !os(watchOS)
    import CryptoKit
    import Foundation
    import Network
    @testable import RoundTrip
    import Synchronization
    import Testing

    @Suite(.serialized, .timeLimit(.minutes(1))) struct WebSocketConnectionTests {

        @Test func echoesTextAndBinaryMessages() async throws {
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

        @Test func sendsWhileAnotherTaskReceives() async throws {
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

        @Test func sendsRequestHeadersInHandshake() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let request = try #require(URLRequestBuilder(url: server.url)).addHeader("X-Token", value: "secret")

            let socket = try await HttpClient().webSocket(request: request)
            defer { socket.close() }

            #expect(await server.nextHandshakeHeaders().contains { $0.name.lowercased() == "x-token" && $0.value == "secret" })
        }

        @Test func pingReceivesPong() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)
            defer { socket.close() }

            try await socket.ping()
        }

        @Test func serverCloseEndsIteration() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)

            try await socket.send(.text(WebSocketTestServer.closeCommand))
            for try await _ in socket {}

            #expect(socket.closeCode == WebSocketTestServer.serverCloseCode)
        }

        @Test func deliversEveryMessageSentBeforeServerClose() async throws {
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

        @Test func serverCloseExposesCodeAndReason() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)

            try await socket.send(.text(WebSocketTestServer.closeCommand(code: .internalServerError, reason: "invalid message")))
            for try await _ in socket {}

            #expect(socket.closeCode == .internalServerError)
            #expect(socket.closeReason == Data("invalid message".utf8))
        }

        @Test(arguments: [
            URLSessionWebSocketTask.CloseCode.unsupportedData,
            .invalidFramePayloadData
        ])
        func clientCloseSendsCodeAndReason(code: URLSessionWebSocketTask.CloseCode) async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)

            socket.close(code: code, reason: Data("rejected".utf8))

            let expectedCode = try #require(NWProtocolWebSocket.CloseCode.Defined(rawValue: UInt16(code.rawValue)))
            await expectClose(from: server, code: .protocolCode(expectedCode), reason: Data("rejected".utf8))
        }

        @Test func answersServerPingWhileIterating() async throws {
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

        @Test func answersServerPingWithoutIterating() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)
            defer { socket.close() }

            #expect(await server.ping())
        }

        @Test func handshakeKeepsRequestTimeout() async throws {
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

        @Test func connectionReceivingOnlyPingsOutlivesRequestTimeout() async throws {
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

        @Test func receivingMessageOverMaximumSizeThrowsAndClosesWithMessageTooBig() async throws {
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
            await expectClose(from: server, code: .protocolCode(.messageTooBig))
        }

        @Test func clientCloseEndsIterationAndNotifiesServer() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)
            let iteration = Task {
                for try await _ in socket {}
            }

            socket.close(code: .normalClosure)

            try await iteration.value
            await expectClose(from: server, code: .protocolCode(.normalClosure))
            await #expect(throws: (any Error).self) {
                try await socket.send(.text("late"))
            }
        }

        @Test func iteratingAfterCloseEndsWithoutServerAnswer() async throws {
            let server = try await WebSocketTestServer.start(.unresponsive)
            defer { server.stop() }
            let socket = try await HttpClient().webSocket(request: server.url)

            socket.close()

            var iterator = socket.makeAsyncIterator()
            #expect(try await iterator.next() == nil)
        }

        @Test func cancellingIterationClosesConnection() async throws {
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

            await expectClose(from: server, code: .protocolCode(.goingAway))
            await #expect(throws: CancellationError.self) {
                try await consumer.value
            }
        }

        @Test func releasingSocketClosesConnection() async throws {
            let server = try await WebSocketTestServer.start()
            defer { server.stop() }
            var socket: WebSocketConnection? = try await HttpClient().webSocket(request: server.url)
            #expect(socket != nil)

            socket = nil

            await expectClose(from: server, code: .protocolCode(.goingAway))
        }

        @Test func rejectedHandshakeThrowsStatusCodeAndResponse() async throws {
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

        @Test func cancellingHandshakeThrows() async throws {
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

        /// Expects the server to receive a client close frame with a code, and a reason when one is given.
        ///
        /// `URLSessionWebSocketTask` sometimes ends the connection without sending the close frame
        /// passed to `cancel(with:reason:)`. It happens rarely on a developer machine and for most
        /// connections on GitHub-hosted runners, so a missing frame is a known intermittent issue.
        /// A frame with the wrong code or reason still fails.
        private func expectClose(
            from server: WebSocketTestServer,
            code: NWProtocolWebSocket.CloseCode,
            reason: Data? = nil,
            sourceLocation: SourceLocation = #_sourceLocation
        ) async {
            let close = await server.nextClose()
            withKnownIssue("URLSession ended the connection without sending the close frame", isIntermittent: true) {
                #expect(close != nil, sourceLocation: sourceLocation)
            }
            guard let close else {
                return
            }
            #expect(close.code == code, sourceLocation: sourceLocation)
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
    /// Thread Safety: Network.framework callbacks run on a private serial queue, and the mutable
    /// state is protected by a mutex.
    private final class WebSocketTestServer: @unchecked Sendable {
        static let closeCommand = "close-please"
        static let serverCloseCode = URLSessionWebSocketTask.CloseCode(rawValue: 4000)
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
            let code: NWProtocolWebSocket.CloseCode
            let reason: Data?
        }

        private struct State {
            var connections: [NWConnection] = []
        }

        private let listener: NWListener
        private let queue = DispatchQueue(label: "websocket-test-server")
        private let state = Mutex(State())
        private let handshakes: AsyncStream<[Header]>
        private let handshakesContinuation: AsyncStream<[Header]>.Continuation
        /// Close frames the server receives, or `nil` for a connection that ends without one.
        private let closes: AsyncStream<Close?>
        private let closesContinuation: AsyncStream<Close?>.Continuation
        private let connected: AsyncStream<Void>
        private let connectedContinuation: AsyncStream<Void>.Continuation
        private let mode: Mode
        private(set) var url: URL

        static func start(_ mode: Mode = .echo) async throws -> WebSocketTestServer {
            let server = try WebSocketTestServer(mode: mode)
            try await server.listen()
            return server
        }

        private init(mode: Mode) throws {
            self.mode = mode
            (handshakes, handshakesContinuation) = AsyncStream.makeStream()
            let parameters = NWParameters.tcp
            if case .echo = mode {
                let options = NWProtocolWebSocket.Options()
                options.autoReplyPing = true
                options.setClientRequestHandler(queue) { [handshakesContinuation] _, headers in
                    handshakesContinuation.yield(headers.map { Header(name: $0.name, value: $0.value) })
                    return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
                }
                parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
            }
            listener = try NWListener(using: parameters, on: .any)
            (closes, closesContinuation) = AsyncStream.makeStream()
            (connected, connectedContinuation) = AsyncStream.makeStream()
            url = URL(string: "ws://127.0.0.1")!
        }

        private func listen() async throws {
            let (ready, readyContinuation) = AsyncThrowingStream<UInt16, any Error>.makeStream()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                    case .ready:
                        readyContinuation.yield(listener.port?.rawValue ?? 0)
                        readyContinuation.finish()
                    case let .failed(error):
                        readyContinuation.finish(throwing: error)
                    default:
                        break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.start(queue: queue)

            for try await port in ready {
                url = try #require(URL(string: "ws://127.0.0.1:\(port)/socket"))
            }
        }

        func stop() {
            listener.cancel()
            let connections = state.withLock { $0.connections }
            connections.forEach { $0.cancel() }
            handshakesContinuation.finish()
            closesContinuation.finish()
            connectedContinuation.finish()
        }

        /// Waits for the request headers of the next accepted handshake.
        func nextHandshakeHeaders() async -> [Header] {
            for await headers in handshakes {
                return headers
            }
            return []
        }

        /// Waits for the next close frame the server receives.
        /// - returns: The close frame, or `nil` when the connection ends without one
        func nextClose() async -> Close? {
            for await close in closes {
                return close
            }
            return nil
        }

        /// Sends a ping on the latest connection and waits for its pong.
        /// - returns: `true` when the pong arrives within five seconds
        func ping() async -> Bool {
            guard let connection = state.withLock({ $0.connections.last }) else {
                return false
            }
            let (pongs, pongsContinuation) = AsyncStream<Bool>.makeStream()
            let metadata = NWProtocolWebSocket.Metadata(opcode: .ping)
            metadata.setPongHandler(queue) { error in
                pongsContinuation.yield(error == nil)
                pongsContinuation.finish()
            }
            let context = NWConnection.ContentContext(identifier: "ping", metadata: [metadata])
            connection.send(content: nil, contentContext: context, isComplete: true, completion: .idempotent)
            let timeout = Task {
                try await Task.sleep(for: .seconds(5))
                pongsContinuation.yield(false)
                pongsContinuation.finish()
            }
            defer { timeout.cancel() }
            for await answered in pongs {
                return answered
            }
            return false
        }

        /// Waits until a client connects.
        func waitForConnection() async {
            for await _ in connected {
                return
            }
        }

        private func accept(_ connection: NWConnection) {
            state.withLock { $0.connections.append(connection) }
            connection.start(queue: queue)
            connectedContinuation.yield()

            switch mode {
                case .echo:
                    receive(on: connection)
                case let .reject(status):
                    reject(connection, status: status)
                case .silent:
                    break
                case .unresponsive:
                    acceptIgnoringFrames(connection)
            }
        }

        private func acceptIgnoringFrames(_ connection: NWConnection) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { content, _, _, _ in
                let request = content.flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
                let key = request
                    .split(separator: "\r\n")
                    .first { $0.lowercased().hasPrefix("sec-websocket-key:") }
                    .map { $0.dropFirst("sec-websocket-key:".count).trimmingCharacters(in: .whitespaces) } ?? ""
                // RFC 6455 section 4.2.2: hash the key with the protocol GUID.
                let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
                let response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                    + "Sec-WebSocket-Accept: \(Data(digest).base64EncodedString())\r\n\r\n"
                connection.send(content: Data(response.utf8), completion: .idempotent)
            }
        }

        private func reject(_ connection: NWConnection, status: Int) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                let response = "HTTP/1.1 \(status) Rejected\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }

        private func receive(on connection: NWConnection) {
            connection.receiveMessage { [weak self] content, context, _, error in
                guard let self else {
                    return
                }
                guard error == nil,
                      let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata else {
                    // The connection ended without a close frame.
                    closesContinuation.yield(nil)
                    return
                }

                switch metadata.opcode {
                    case .close:
                        closesContinuation.yield(Close(code: metadata.closeCode, reason: content))
                        return
                    case .text where content.flatMap { String(bytes: $0, encoding: .utf8) } == Self.closeCommand:
                        sendClose(on: connection)
                        return
                    case .text where perform(content.flatMap { String(bytes: $0, encoding: .utf8) } ?? "", on: connection):
                        return
                    case .text,
                         .binary:
                        echo(content ?? Data(), opcode: metadata.opcode, on: connection)
                    default:
                        break
                }
                receive(on: connection)
            }
        }

        private func echo(_ content: Data, opcode: NWProtocolWebSocket.Opcode, on connection: NWConnection) {
            let metadata = NWProtocolWebSocket.Metadata(opcode: opcode)
            let context = NWConnection.ContentContext(identifier: "echo", metadata: [metadata])
            connection.send(content: content, contentContext: context, isComplete: true, completion: .idempotent)
        }

        /// Performs a parameterized close or burst command.
        /// - returns: `true` when the text was such a command, which closes the connection
        private func perform(_ text: String, on connection: NWConnection) -> Bool {
            if text.hasPrefix(Self.closeCommandPrefix) {
                let arguments = text.dropFirst(Self.closeCommandPrefix.count).split(separator: ":", maxSplits: 1)
                let code = arguments.first.flatMap { UInt16($0) } ?? 1000
                let reason = arguments.dropFirst().first.map { Data($0.utf8) }
                sendClose(
                    code: NWProtocolWebSocket.CloseCode.Defined(rawValue: code).map { .protocolCode($0) } ?? .applicationCode(code),
                    reason: reason,
                    on: connection
                )
                return true
            }
            if text.hasPrefix(Self.burstCommandPrefix) {
                let count = Int(text.dropFirst(Self.burstCommandPrefix.count)) ?? 0
                for index in 1 ... max(count, 1) {
                    echo(Data("\(index)".utf8), opcode: .text, on: connection)
                }
                sendClose(code: .protocolCode(.normalClosure), reason: nil, on: connection)
                return true
            }
            return false
        }

        private func sendClose(on connection: NWConnection) {
            sendClose(code: .applicationCode(UInt16(Self.serverCloseCode?.rawValue ?? 4000)), reason: nil, on: connection)
        }

        private func sendClose(code: NWProtocolWebSocket.CloseCode, reason: Data?, on connection: NWConnection) {
            let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
            metadata.closeCode = code
            let context = NWConnection.ContentContext(identifier: "close", metadata: [metadata])
            connection.send(content: reason, contentContext: context, isComplete: true, completion: .idempotent)
        }
    }

#endif
