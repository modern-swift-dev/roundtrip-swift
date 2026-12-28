#if os(Linux)
    import Foundation
    import FoundationNetworking
    import NIOCore
    import NIOHTTP1
    import NIOPosix
    import NIOSSL
    import NIOWebSocket
    import Synchronization

    /// The WebSocket client behind ``WebSocketConnection`` on Linux.
    ///
    /// FoundationNetworking delegates WebSockets to libcurl, which most distributions build
    /// without WebSocket support, so Linux uses a SwiftNIO client with the same behavior as
    /// `URLSessionWebSocketTask` on Apple platforms.
    ///
    /// Thread Safety: the channel handlers run on the channel's event loop, and the state they
    /// share with the calling tasks is protected by a mutex.
    final class NIOWebSocketClient: Sendable {
        /// The largest message the client receives, the same as `URLSessionWebSocketTask`.
        private static let maximumMessageSize = 1 << 20

        /// The most fragments a message can have. Empty fragments don't count toward the size, but take memory.
        private static let maximumFragmentCount = 1 << 14

        /// How long a close waits for the server, which may not answer or not read, before closing the connection.
        fileprivate static let closeTimeout = TimeAmount.seconds(5)

        private static let tlsContext = Result { try NIOSSLContext(configuration: .makeClientConfiguration()) }

        private let channel: any Channel
        private let inbox: Inbox

        private init(channel: any Channel, inbox: Inbox) {
            self.channel = channel
            self.inbox = inbox
        }

        var closeCode: URLSessionWebSocketTask.CloseCode? {
            inbox.state.withLock { $0.closeCode }
        }

        var closeReason: Data? {
            inbox.state.withLock { $0.closeReason }
        }

        /// Sends a message.
        /// - parameter completion: Called with `nil` when the message is written, or with an error
        ///   when the connection is closed.
        func send(_ message: WebSocketConnection.Message, completion: @escaping @Sendable (any Error?) -> Void) {
            guard inbox.isOpen else {
                completion(POSIXError(.ENOTCONN))
                return
            }

            let frame = switch message {
                case let .text(text):
                    WebSocketFrame(fin: true, opcode: .text, maskKey: .random(), data: ByteBuffer(string: text))
                case let .data(data):
                    WebSocketFrame(fin: true, opcode: .binary, maskKey: .random(), data: ByteBuffer(bytes: data))
            }
            channel.writeAndFlush(frame).whenComplete { result in
                switch result {
                    case .success: completion(nil)
                    case .failure: completion(POSIXError(.ENOTCONN))
                }
            }
        }

        /// Sends a ping.
        /// - parameter completion: Called with `nil` when the pong arrives, or with the error that
        ///   ends the connection first.
        func ping(_ completion: @escaping PongHandler) {
            let id: UInt64? = inbox.state.withLock { state in
                guard state.isOpen else {
                    return nil
                }
                state.lastPingID += 1
                state.pings.append((state.lastPingID, completion))
                return state.lastPingID
            }
            guard let id else {
                completion(POSIXError(.ENOTCONN))
                return
            }
            // A failed write closes the channel, which fails the pending pings.
            channel.writeAndFlush(WebSocketFrame(fin: true, opcode: .ping, maskKey: .random(), data: ByteBuffer(integer: id)), promise: nil)
        }

        /// Sends a close frame, which has no code for `noStatusReceived`, ends iteration, and closes the connection once the server answers.
        func close(code: URLSessionWebSocketTask.CloseCode, reason: Data?) {
            guard let sendsFrame = inbox.closeLocally(code: code, reason: reason) else {
                return
            }
            // A full inbox may have paused reading, and the server's close frame is still to come.
            channel.read()
            guard sendsFrame else {
                channel.close(promise: nil)
                return
            }

            var data = ByteBuffer()
            if code != .noStatusReceived {
                data.writeInteger(UInt16(truncatingIfNeeded: code.rawValue))
                if let reason {
                    data.writeBytes(reason)
                }
            }
            channel.writeAndFlush(WebSocketFrame(fin: true, opcode: .connectionClose, maskKey: .random(), data: data), promise: nil)
            let channel = channel
            channel.eventLoop.scheduleTask(in: Self.closeTimeout) {
                channel.close(promise: nil)
            }
        }

        func receive() async throws -> WebSocketConnection.Message? {
            let message = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    if inbox.receive(continuation) {
                        channel.read()
                    }
                }
            } onCancel: {
                close(code: .goingAway, reason: nil)
            }
            if message == nil, Task.isCancelled {
                throw CancellationError()
            }
            return message
        }
    }

    // MARK: - Handshake

    extension NIOWebSocketClient {

        /// Connects and waits for the server to accept the WebSocket handshake.
        ///
        /// - parameter request: The request, with a `ws`, `wss`, `http` or `https` URL
        /// - parameter configuration: The configuration of the session that opens the connection.
        ///   It provides the additional headers and the request timeout.
        /// - throws: `ApiError.invalidStatusCode` for a status other than `101`, `URLError.cancelled`
        ///   when the calling task is cancelled, `URLError.timedOut` when the handshake outlasts the
        ///   request timeout, or another `URLError` for the transport failure.
        static func connect(_ request: URLRequest, configuration: URLSessionConfiguration) async throws -> NIOWebSocketClient {
            let endpoint = try WebSocketEndpoint(request)
            let head = HTTPRequestHead(
                version: .http1_1,
                method: .GET,
                uri: endpoint.target,
                headers: handshakeHeaders(request, configuration: configuration, endpoint: endpoint)
            )
            let abort = HandshakeAbort()
            let timer = handshakeTimeout(request, configuration: configuration).map { timeout in
                // Capped at a day, so that a huge interval still converts to nanoseconds.
                let timeout = TimeAmount.nanoseconds(Int64(min(timeout, 86400) * 1_000_000_000))
                return MultiThreadedEventLoopGroup.singleton.next().scheduleTask(in: timeout) {
                    abort.abort(URLError(.timedOut))
                }
            }
            defer { timer?.cancel() }

            // SwiftNIO does not cancel a DNS query or a connection attempt, so another task waits for them.
            let opening = Task {
                defer { abort.outcome.finish(nil) }
                return try await open(endpoint, head: head, abort: abort)
            }
            try await withTaskCancellationHandler {
                try await abort.outcome.wait {}
            } onCancel: {
                abort.abort(URLError(.cancelled))
            }
            let client = try await opening.value
            // The handshake can succeed just before the cancellation.
            if Task.isCancelled {
                client.close(code: .goingAway, reason: nil)
                throw URLError(.cancelled)
            }
            return client
        }

        /// How long the handshake may take, or `nil` for no limit.
        ///
        /// The timeout of the request applies when it differs from the default of `URLRequest`.
        static func handshakeTimeout(_ request: URLRequest, configuration: URLSessionConfiguration) -> TimeInterval? {
            let timeout = request.timeoutInterval == 60 ? configuration.timeoutIntervalForRequest : request.timeoutInterval
            return timeout > 0 ? timeout : nil
        }

        /// Runs the handshake until it ends or the abort closes its channels.
        private static func open(_ endpoint: WebSocketEndpoint, head: HTTPRequestHead, abort: HandshakeAbort) async throws -> NIOWebSocketClient {
            let inbox = Inbox()
            do {
                let (channel, upgrade) = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                    // The timer of the handshake covers connecting. SwiftNIO would stop after 10 seconds.
                    .connectTimeout(.hours(24))
                    .connect(host: endpoint.host, port: endpoint.port) { channel in
                        channel.eventLoop.makeCompletedFuture {
                            try abort.register(channel)
                            return try (channel, configure(channel, endpoint: endpoint, head: head, inbox: inbox, abort: abort))
                        }
                    }
                do {
                    switch try await upgrade.get() {
                        case .upgraded:
                            return NIOWebSocketClient(channel: channel, inbox: inbox)
                        case let .rejected(response):
                            let head = try await response.get()
                            throw ApiError.invalidStatusCode(Int(head.status.code), ApiResponse(data: nil, response: httpResponse(head, url: endpoint.url)))
                    }
                } catch {
                    channel.close(promise: nil)
                    throw error
                }
            } catch let error as ApiError {
                throw error
            } catch is NIOHTTPClientUpgradeError {
                throw URLError(.badServerResponse)
            } catch {
                throw transportError(abort.transportFailure ?? error)
            }
        }

        private enum UpgradeResult: Sendable {
            case upgraded

            /// The server answered with another status. The future gives its response head.
            case rejected(EventLoopFuture<HTTPResponseHead>)
        }

        private static func configure(
            _ channel: any Channel,
            endpoint: WebSocketEndpoint,
            head: HTTPRequestHead,
            inbox: Inbox,
            abort: HandshakeAbort
        ) throws -> EventLoopFuture<UpgradeResult> {
            let pipeline = channel.pipeline.syncOperations
            if endpoint.usesTLS {
                let serverHostname = (try? SocketAddress(ipAddress: endpoint.host, port: 0)) == nil ? endpoint.host : nil
                try pipeline.addHandler(NIOSSLClientHandler(context: tlsContext.get(), serverHostname: serverHostname))
            }

            let streamEnd = HandshakeStreamEndHandler(abort: abort)
            try pipeline.addHandler(streamEnd)
            let boundStreamEnd = NIOLoopBound(streamEnd, eventLoop: channel.eventLoop)

            // `FrameHandler` answers protocol errors itself: `WebSocketProtocolErrorHandler` can
            // close the channel before it forwards the error, which hides why the connection ended.
            let upgrader = NIOTypedWebSocketClientUpgrader<UpgradeResult>(
                maxFrameSize: maximumMessageSize,
                enableAutomaticErrorHandling: false
            ) { channel, response in
                channel.eventLoop.makeCompletedFuture {
                    try checkSubprotocol(of: response, offered: head.headers)
                    try channel.pipeline.syncOperations.addHandlers(
                        FrameValidator(),
                        NIOWebSocketFrameAggregator(
                            minNonFinalFragmentSize: 0,
                            maxAccumulatedFrameCount: maximumFragmentCount,
                            maxAccumulatedFrameSize: maximumMessageSize
                        ),
                        FrameHandler(inbox: inbox)
                    )
                    channel.pipeline.syncOperations.removeHandler(boundStreamEnd.value, promise: nil)
                    return .upgraded
                }
            }
            let upgradeConfiguration = NIOTypedHTTPClientUpgradeConfiguration<UpgradeResult>(
                upgradeRequestHead: head,
                upgraders: [upgrader]
            ) { channel in
                channel.eventLoop.makeCompletedFuture {
                    let recorder = ResponseHeadRecorder(promise: channel.eventLoop.makePromise())
                    try channel.pipeline.syncOperations.addHandler(recorder)
                    return .rejected(recorder.promise.futureResult)
                }
            }
            var configuration = NIOUpgradableHTTPClientPipelineConfiguration(upgradeConfiguration: upgradeConfiguration)
            // Frames the server sends right after its `101` response belong to the WebSocket.
            configuration.leftOverBytesStrategy = .forwardBytes
            return try pipeline.configureUpgradableHTTPClientPipeline(configuration: configuration)
        }

        /// The server may pick one of the offered subprotocols, or none.
        private static func checkSubprotocol(of response: HTTPResponseHead, offered: HTTPHeaders) throws {
            let name = "Sec-WebSocket-Protocol"
            let picked = response.headers[name]
            guard picked.isEmpty || (picked.count == 1 && offered[canonicalForm: name].contains(Substring(picked[0]))) else {
                throw URLError(.badServerResponse)
            }
        }

        /// The session's additional headers and the request's headers, without the ones the handshake sets.
        private static func handshakeHeaders(_ request: URLRequest, configuration: URLSessionConfiguration, endpoint: WebSocketEndpoint) -> HTTPHeaders {
            var fields: [String: (name: String, value: String)] = [:]
            for case let (name as String, value) in configuration.httpAdditionalHeaders ?? [:] {
                fields[name.lowercased()] = (name, "\(value)")
            }
            for (name, value) in request.allHTTPHeaderFields ?? [:] {
                fields[name.lowercased()] = (name, value)
            }

            var headers = HTTPHeaders([("Host", endpoint.hostHeader)])
            for (key, field) in fields.sorted(by: { $0.key < $1.key }) where !reservedHeaders.contains(key) {
                headers.add(name: field.name, value: field.value)
            }
            return headers
        }

        private static let reservedHeaders: Set<String> = [
            "connection",
            "content-length",
            "host",
            "sec-websocket-accept",
            "sec-websocket-extensions",
            "sec-websocket-key",
            "sec-websocket-version",
            "transfer-encoding",
            "upgrade"
        ]

        private static func httpResponse(_ head: HTTPResponseHead, url: URL) -> HTTPURLResponse? {
            var fields: [String: String] = [:]
            for (name, value) in head.headers {
                fields[name] = fields[name].map { "\($0), \(value)" } ?? value
            }
            return HTTPURLResponse(url: url, statusCode: Int(head.status.code), httpVersion: "HTTP/1.1", headerFields: fields)
        }

        /// Maps a SwiftNIO connection error to the `URLError` `URLSession` reports for it.
        private static func transportError(_ error: any Error) -> any Error {
            switch error {
                case is URLError,
                     is CancellationError:
                    error
                case let error as NIOConnectionError where error.connectionErrors.isEmpty:
                    URLError(.cannotFindHost)
                case is NIOConnectionError:
                    URLError(.cannotConnectToHost)
                case ChannelError.connectTimeout:
                    URLError(.timedOut)
                case is NIOSSLError,
                     is BoringSSLError,
                     is NIOSSLExtraError:
                    URLError(.secureConnectionFailed)
                default:
                    URLError(.networkConnectionLost)
            }
        }
    }

    /// The connection details of a WebSocket URL.
    struct WebSocketEndpoint {
        let url: URL

        /// The IP address, or the host name in its encoded (punycode) form.
        let host: String
        let port: Int
        let usesTLS: Bool

        /// The request target: the percent-encoded path and query.
        let target: String

        var hostHeader: String {
            let host = host.contains(":") ? "[\(host)]" : host
            return port == (usesTLS ? 443 : 80) ? host : "\(host):\(port)"
        }

        init(_ request: URLRequest) throws {
            guard let url = request.url,
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
                  let host = components.host, let encodedHost = components.encodedHost, !host.isEmpty else {
                throw URLError(.badURL)
            }

            switch components.scheme?.lowercased() {
                case "ws",
                     "http":
                    usesTLS = false
                case "wss",
                     "https":
                    usesTLS = true
                default:
                    throw URLError(.unsupportedURL)
            }
            self.url = url
            self.host = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : encodedHost
            port = components.port ?? (usesTLS ? 443 : 80)
            let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
            target = components.percentEncodedQuery.map { "\(path)?\($0)" } ?? path
        }
    }

    /// Ends a handshake early, and records why its transport failed.
    private final class HandshakeAbort: Sendable {
        private struct State {
            var channels: [any Channel] = []
            var isAborted = false
            var transportFailure: any Error?
        }

        private let state = Mutex(State())

        /// Finishes when the handshake ends, or with the error that aborts it.
        let outcome = OutcomeWait()

        /// The first error of the transport, which explains why the handshake failed.
        var transportFailure: any Error? {
            state.withLock { $0.transportFailure }
        }

        func recordTransportFailure(_ error: any Error) {
            state.withLock { $0.transportFailure = $0.transportFailure ?? error }
        }

        /// Adds a channel to close when the handshake aborts. A host with several addresses gets one for each attempt.
        func register(_ channel: any Channel) throws {
            try state.withLock { state in
                guard !state.isAborted else {
                    throw URLError(.cancelled)
                }
                state.channels.append(channel)
            }
        }

        /// Gives up on the handshake and closes its channels, unless the handshake already ended.
        func abort(_ reason: URLError) {
            guard outcome.finish(.failure(reason)) else {
                return
            }
            let channels = state.withLock { state in
                state.isAborted = true
                return state.channels
            }
            for channel in channels {
                channel.close(promise: nil)
            }
        }
    }

    /// Holds back the end of the connection while the handshake runs.
    ///
    /// SwiftNIO adds the WebSocket handlers one event loop tick after it reads the handshake response.
    /// The server can close the connection in between. The HTTP handlers must not see that, because
    /// they would drop the frames that arrived with the response. The channel removes its handlers
    /// after those frames are delivered, which ends the handshake or the inbox.
    private final class HandshakeStreamEndHandler: ChannelInboundHandler, RemovableChannelHandler {
        typealias InboundIn = ByteBuffer

        private let abort: HandshakeAbort

        init(abort: HandshakeAbort) {
            self.abort = abort
        }

        /// The transport closes the channel after an error.
        func errorCaught(context _: ChannelHandlerContext, error: any Error) {
            abort.recordTransportFailure(error)
        }

        func channelInactive(context _: ChannelHandlerContext) {}
    }

    /// Captures the head of a response that declines the upgrade, then closes the channel.
    private final class ResponseHeadRecorder: ChannelInboundHandler, RemovableChannelHandler {
        typealias InboundIn = HTTPClientResponsePart

        let promise: EventLoopPromise<HTTPResponseHead>

        init(promise: EventLoopPromise<HTTPResponseHead>) {
            self.promise = promise
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            if case let .head(head) = unwrapInboundIn(data) {
                promise.succeed(head)
                context.close(promise: nil)
            }
        }

        func errorCaught(context: ChannelHandlerContext, error _: any Error) {
            context.close(promise: nil)
        }

        func handlerRemoved(context _: ChannelHandlerContext) {
            promise.fail(URLError(.networkConnectionLost))
        }
    }

    // MARK: - Connection state

    /// Called once with `nil` when a pong arrives, or with the error that ends the connection.
    typealias PongHandler = @Sendable (any Error?) -> Void

    /// The state the frame handler shares with the tasks that use the connection.
    private final class Inbox: Sendable {
        /// How many bytes of messages wait for the consumer before the client stops reading, so that
        /// the server has to slow down.
        private static let maximumBufferedSize = 1 << 20

        struct State {
            var messages = CircularBuffer<WebSocketConnection.Message>()
            var bufferedSize = 0

            /// Whether the channel wanted to read while the inbox was full.
            var isReadPaused = false
            var receiver: CheckedContinuation<WebSocketConnection.Message?, any Error>?
            var lastPingID: UInt64 = 0
            var pings: [(id: UInt64, handler: PongHandler)] = []

            /// How the connection ended, once a close frame arrived or the connection failed.
            var ending: Result<Void, any Error>?
            var isClosedLocally = false
            var closeCode: URLSessionWebSocketTask.CloseCode?
            var closeReason: Data?

            var isOpen: Bool {
                ending == nil && !isClosedLocally
            }

            var isFull: Bool {
                bufferedSize >= Inbox.maximumBufferedSize
            }

            mutating func append(_ message: WebSocketConnection.Message) {
                messages.append(message)
                bufferedSize += message.bufferedSize
            }

            mutating func popFirst() -> WebSocketConnection.Message? {
                let message = messages.popFirst()
                bufferedSize -= message?.bufferedSize ?? 0
                return message
            }

            mutating func takeWaiters() -> (CheckedContinuation<WebSocketConnection.Message?, any Error>?, [PongHandler]) {
                defer {
                    receiver = nil
                    pings = []
                }
                return (receiver, pings.map(\.handler))
            }
        }

        let state = Mutex(State())

        var isOpen: Bool {
            state.withLock { $0.isOpen }
        }

        /// Whether the channel may read more. When the inbox is full, a later
        /// ``receive(_:)`` tells its caller to read again.
        func allowsReading() -> Bool {
            state.withLock { state in
                state.isReadPaused = state.isFull
                return !state.isReadPaused
            }
        }

        /// Resumes the continuation with the next message, now or when it arrives.
        /// - returns: Whether taking the message made room for a channel that paused reading.
        func receive(_ continuation: CheckedContinuation<WebSocketConnection.Message?, any Error>) -> Bool {
            let (result, resumesReading): (Result<WebSocketConnection.Message?, any Error>?, Bool) = state.withLock { state in
                if state.isClosedLocally {
                    return (.success(nil), false)
                }
                if let message = state.popFirst() {
                    let resumesReading = state.isReadPaused && !state.isFull
                    if resumesReading {
                        state.isReadPaused = false
                    }
                    return (.success(message), resumesReading)
                }
                switch state.ending {
                    case .success:
                        return (.success(nil), false)
                    case let .failure(error):
                        return (.failure(error), false)
                    case nil:
                        state.receiver = continuation
                        return (nil, false)
                }
            }
            if let result {
                continuation.resume(with: result)
            }
            return resumesReading
        }

        func deliver(_ message: WebSocketConnection.Message) {
            let receiver = state.withLock { state in
                guard let receiver = state.receiver else {
                    // Nothing receives messages after a local close.
                    if !state.isClosedLocally {
                        state.append(message)
                    }
                    return nil as CheckedContinuation<WebSocketConnection.Message?, any Error>?
                }
                state.receiver = nil
                return receiver
            }
            receiver?.resume(returning: message)
        }

        /// Completes the ping a pong answers, and the earlier ones: a server may answer only the
        /// latest ping it received. Any other pong is unsolicited and ignored.
        func receivePong(id: UInt64?) {
            let answered: [PongHandler] = state.withLock { state in
                guard let id, let index = state.pings.firstIndex(where: { $0.id == id }) else {
                    return []
                }
                defer { state.pings.removeSubrange(...index) }
                return state.pings[...index].map(\.handler)
            }
            for handler in answered {
                handler(nil)
            }
        }

        /// Records the server's close frame.
        /// - returns: Whether the client answers with its own close frame, which it does unless it closed first.
        func receiveClose(code: URLSessionWebSocketTask.CloseCode, reason: Data?) -> Bool {
            let (isAnswer, receiver, pings) = state.withLock { state in
                if state.closeCode == nil {
                    state.closeCode = code
                    state.closeReason = reason
                }
                let isAnswer = state.isClosedLocally
                if state.ending == nil {
                    state.ending = .success(())
                }
                let (receiver, pings) = state.takeWaiters()
                return (isAnswer, receiver, pings)
            }
            receiver?.resume(returning: nil)
            for ping in pings {
                ping(POSIXError(.ENOTCONN))
            }
            return !isAnswer
        }

        /// Records a local close.
        /// - returns: `nil` when the client already closed, otherwise whether it still sends a close frame.
        func closeLocally(code: URLSessionWebSocketTask.CloseCode, reason: Data?) -> Bool? {
            let (sendsFrame, receiver, pings) = state.withLock { state in
                guard !state.isClosedLocally else {
                    return (nil as Bool?, nil as CheckedContinuation<WebSocketConnection.Message?, any Error>?, [PongHandler]())
                }
                state.isClosedLocally = true
                state.messages.removeAll()
                state.bufferedSize = 0
                let sendsFrame = state.ending == nil
                if sendsFrame {
                    state.closeCode = code
                    state.closeReason = reason
                }
                let (receiver, pings) = state.takeWaiters()
                return (sendsFrame, receiver, pings)
            }
            receiver?.resume(returning: nil)
            for ping in pings {
                ping(POSIXError(.ENOTCONN))
            }
            return sendsFrame
        }

        func fail(_ error: any Error) {
            let (receiver, pings) = state.withLock { state in
                if state.ending == nil {
                    state.ending = .failure(error)
                }
                return state.takeWaiters()
            }
            receiver?.resume(throwing: error)
            for ping in pings {
                ping(error)
            }
        }
    }

    // MARK: - Frames

    private extension WebSocketConnection.Message {
        /// What the message counts for in a full inbox. Empty messages take space too.
        var bufferedSize: Int {
            let payload = switch self {
                case let .text(text): text.utf8.count
                case let .data(data): data.count
            }
            return payload + MemoryLayout<Self>.stride
        }
    }

    /// A frame that breaks a rule of RFC 6455 that SwiftNIO does not check.
    private struct InvalidFrameError: Error {
        let closeCode: WebSocketErrorCode
    }

    /// Rejects masked frames, reserved bits and reserved opcodes. The client negotiates no extension that uses them.
    private final class FrameValidator: ChannelInboundHandler {
        typealias InboundIn = WebSocketFrame
        typealias InboundOut = WebSocketFrame

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let frame = unwrapInboundIn(data)
            let isKnown = switch frame.opcode {
                case .binary,
                     .connectionClose,
                     .continuation,
                     .ping,
                     .pong,
                     .text: true
                default: false
            }
            guard isKnown, frame.maskKey == nil, !frame.rsv1, !frame.rsv2, !frame.rsv3 else {
                context.fireErrorCaught(InvalidFrameError(closeCode: .protocolError))
                return
            }
            context.fireChannelRead(data)
        }
    }

    /// Delivers the messages, answers pings and close frames, and reports failures.
    private final class FrameHandler: ChannelDuplexHandler, RemovableChannelHandler {
        typealias InboundIn = WebSocketFrame
        typealias OutboundIn = WebSocketFrame
        typealias OutboundOut = WebSocketFrame

        private let inbox: Inbox

        /// Whether the client sent its last frame. It then ignores what the server still sends.
        private var isClosing = false

        init(inbox: Inbox) {
            self.inbox = inbox
        }

        func read(context: ChannelHandlerContext) {
            if inbox.allowsReading() {
                context.read()
            }
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            guard !isClosing else {
                return
            }
            let frame = unwrapInboundIn(data)
            switch frame.opcode {
                case .text:
                    guard let text = String(validating: frame.data.readableBytesView, as: UTF8.self) else {
                        errorCaught(context: context, error: InvalidFrameError(closeCode: .dataInconsistentWithMessage))
                        return
                    }
                    inbox.deliver(.text(text))
                case .binary:
                    inbox.deliver(.data(Data(frame.data.readableBytesView)))
                case .ping:
                    let pong = WebSocketFrame(fin: true, opcode: .pong, maskKey: .random(), data: frame.unmaskedData)
                    context.writeAndFlush(wrapOutboundOut(pong), promise: nil)
                case .pong:
                    var payload = frame.unmaskedData
                    inbox.receivePong(id: payload.readInteger())
                case .connectionClose:
                    receiveClose(frame, context: context)
                default:
                    break
            }
        }

        func errorCaught(context: ChannelHandlerContext, error: any Error) {
            guard !isClosing else {
                return
            }
            // Record the error first: closing the channel reports a lost connection.
            switch error {
                case NIOWebSocketError.invalidFrameLength,
                     NIOWebSocketFrameAggregator.Error.accumulatedFrameSizeIsTooLarge,
                     NIOWebSocketFrameAggregator.Error.tooManyFragments:
                    inbox.fail(POSIXError(.EMSGSIZE))
                    sendCloseAndClose(code: .messageTooLarge, context: context)
                case let error as InvalidFrameError:
                    inbox.fail(URLError(.badServerResponse))
                    sendCloseAndClose(code: error.closeCode, context: context)
                case is NIOWebSocketError,
                     is NIOWebSocketFrameAggregator.Error:
                    inbox.fail(URLError(.badServerResponse))
                    sendCloseAndClose(code: .protocolError, context: context)
                default:
                    inbox.fail(URLError(.networkConnectionLost))
                    context.close(promise: nil)
            }
        }

        func channelInactive(context: ChannelHandlerContext) {
            inbox.fail(URLError(.networkConnectionLost))
            context.fireChannelInactive()
        }

        /// A connection that ended during the handshake was inactive before this handler was added.
        func handlerRemoved(context _: ChannelHandlerContext) {
            inbox.fail(URLError(.networkConnectionLost))
        }

        private func receiveClose(_ frame: WebSocketFrame, context: ChannelHandlerContext) {
            var data = frame.unmaskedData
            let code = data.readInteger(as: UInt16.self)
            let reason = data.readableBytes > 0 ? Data(data.readableBytesView) : nil
            let closeCode: URLSessionWebSocketTask.CloseCode = code.map {
                // `URLSessionWebSocketTask.CloseCode` is a closed enum on Linux, like in
                // FoundationNetworking, which also reports codes it does not name this way.
                URLSessionWebSocketTask.CloseCode(rawValue: Int($0)) ?? .unsupportedData
            } ?? .noStatusReceived

            guard inbox.receiveClose(code: closeCode, reason: reason) else {
                isClosing = true
                context.close(promise: nil)
                return
            }
            var answer = ByteBuffer()
            if let code {
                answer.writeInteger(code)
            }
            sendCloseAndClose(payload: answer, context: context)
        }

        private func sendCloseAndClose(code: WebSocketErrorCode, context: ChannelHandlerContext) {
            var data = ByteBuffer()
            data.write(webSocketErrorCode: code)
            sendCloseAndClose(payload: data, context: context)
        }

        /// Sends a close frame and closes the connection, which fails the messages that are still waiting.
        private func sendCloseAndClose(payload: ByteBuffer, context: ChannelHandlerContext) {
            isClosing = true
            let channel = context.channel
            // A server that does not read never takes the frame.
            let timer = context.eventLoop.scheduleTask(in: NIOWebSocketClient.closeTimeout) {
                channel.close(promise: nil)
            }
            let frame = WebSocketFrame(fin: true, opcode: .connectionClose, maskKey: .random(), data: payload)
            context.writeAndFlush(wrapOutboundOut(frame)).whenComplete { _ in
                timer.cancel()
                channel.close(promise: nil)
            }
        }
    }
#endif
