import Foundation
import Synchronization

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// An open WebSocket connection, created by ``HttpClient/webSocket(request:)``.
///
/// Send messages with ``send(_:)`` and iterate the socket to receive them. Sending and
/// receiving are independent, so one task can send while another iterates.
///
/// Iteration ends when the connection closes with a close frame, from either side. Read
/// ``closeCode`` and ``closeReason`` to learn why. Iteration throws when the connection
/// fails without a close frame. Cancelling the iterating task, or a task that waits in
/// ``send(_:)``, closes the connection with `goingAway`. Iterate from one task at a time.
///
/// Releasing the socket and its iterators closes the connection with `goingAway`.
public final class WebSocketConnection: AsyncSequence, Sendable {
    /// The messages of the connection.
    public typealias Element = Message
    /// The error of a connection that fails without a close frame.
    public typealias Failure = any Error

    /// A WebSocket data message.
    public enum Message: Sendable, Hashable {
        /// A text message.
        case text(String)

        /// A binary message.
        case data(Data)
    }

    #if os(Linux)
        private let client: NIOWebSocketClient

        init(client: NIOWebSocketClient) {
            self.client = client
        }

        deinit {
            client.close(code: .goingAway, reason: nil)
        }
    #else
        private let task: URLSessionWebSocketTask
        private let localClose = Mutex<LocalClose?>(nil)

        private enum LocalClose {
            case byClient(code: URLSessionWebSocketTask.CloseCode, reason: Data?)
            /// The connection ended before the client could close it.
            case alreadyEnded
        }

        init(task: URLSessionWebSocketTask) {
            self.task = task
        }

        deinit {
            task.cancel(with: .goingAway, reason: nil)
        }
    #endif

    /// The code of the close frame that ended the connection, or `nil` while none was exchanged.
    ///
    /// On Linux, a code that `URLSessionWebSocketTask.CloseCode` does not name, such as an
    /// application code from 4000 to 4999, is reported as `unsupportedData`.
    public var closeCode: URLSessionWebSocketTask.CloseCode? {
        #if os(Linux)
            client.closeCode
        #else
            if case let .byClient(code, _) = localClose.withLock({ $0 }) {
                code
            } else {
                serverCloseCode
            }
        #endif
    }

    /// The reason of the close frame that ended the connection, if it had one.
    public var closeReason: Data? {
        #if os(Linux)
            client.closeReason
        #else
            if case let .byClient(_, reason) = localClose.withLock({ $0 }) {
                reason
            } else if unknownServerCloseCode == nil {
                task.closeReason
            } else {
                task.closeReason.flatMap { $0.count > 2 ? Data($0.dropFirst(2)) : nil }
            }
        #endif
    }

    /// Sends a message.
    ///
    /// The method waits while the server does not read. Cancelling the calling task ends the wait
    /// and closes the connection with `goingAway`, because the message may be partly sent.
    ///
    /// - parameter message: The message
    /// - throws: `URLError.cancelled` when the calling task is cancelled, which closes the connection,
    ///   or the transport error, including when the connection is closed.
    public func send(_ message: Message) async throws {
        let sent = OutcomeWait()
        try await withTaskCancellationHandler {
            try await sent.wait {
                #if os(Linux)
                    client.send(message, completion: sent.finish)
                #else
                    switch message {
                        case let .text(text):
                            task.send(.string(text), completionHandler: sent.finish)
                        case let .data(data):
                            task.send(.data(data), completionHandler: sent.finish)
                    }
                #endif
            }
        } onCancel: {
            sent.finish(.failure(URLError(.cancelled)))
            close(code: .goingAway)
        }
    }

    /// Sends a ping and waits for the server's pong.
    ///
    /// A timeout or cancellation leaves the connection open. Keep a task iterating the connection:
    /// on Apple platforms, the pong may not be read otherwise.
    ///
    /// - parameter timeout: How long to wait for the pong. The default is 10 seconds.
    /// - throws: `URLError.timedOut` when no pong arrives in time, `CancellationError` when the
    ///   calling task is cancelled, or the transport error, including when the connection is closed.
    public func ping(timeout: Duration = .seconds(10)) async throws {
        // `URLSessionWebSocketTask` may never call its pong handler, so the wait ends without it.
        let pong = OutcomeWait()
        let timer = Task {
            try await Task.sleep(for: timeout)
            pong.finish(.failure(URLError(.timedOut)))
        }
        defer { timer.cancel() }

        try await withTaskCancellationHandler {
            try await pong.wait {
                #if os(Linux)
                    client.ping(pong.finish)
                #else
                    task.sendPing(pongReceiveHandler: pong.finish)
                #endif
            }
        } onCancel: {
            pong.finish(.failure(CancellationError()))
        }
    }

    /// Closes the connection. Iteration then ends.
    ///
    /// The codes `noStatusReceived` (1005), `abnormalClosure` (1006) and `tlsHandshakeFailure` (1015)
    /// can't be sent: the protocol reserves them for reporting how a connection ended. With one of
    /// them, the close frame has no code or reason, and ``closeCode`` is `noStatusReceived`.
    ///
    /// - parameter code: The close code sent to the server
    /// - parameter reason: The close reason sent to the server
    public func close(code: URLSessionWebSocketTask.CloseCode = .normalClosure, reason: Data? = nil) {
        switch code {
            case .abnormalClosure,
                 .invalid,
                 .noStatusReceived,
                 .tlsHandshakeFailure:
                closeConnection(code: .noStatusReceived, reason: nil)
            default:
                closeConnection(code: code, reason: reason)
        }
    }

    private func closeConnection(code: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        #if os(Linux)
            client.close(code: code, reason: reason)
        #else
            localClose.withLock { localClose in
                guard localClose == nil else {
                    return
                }
                let isOpen = task.state == .running && serverCloseCode == nil
                localClose = isOpen ? .byClient(code: code, reason: reason) : .alreadyEnded
            }
            task.cancel(with: code, reason: reason)
        #endif
    }

    /// Creates an iterator that receives from this connection. Iterate from one task at a time.
    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(socket: self)
    }

    /// Receives the messages of a socket.
    public struct AsyncIterator: AsyncIteratorProtocol {
        private let socket: WebSocketConnection

        init(socket: WebSocketConnection) {
            self.socket = socket
        }

        /// Waits for the next message.
        ///
        /// - returns: The message, or `nil` once the connection has closed.
        /// - throws: `CancellationError` when the calling task is cancelled, which closes the connection,
        ///   or the transport error when the connection fails without a close frame.
        public mutating func next() async throws -> Message? {
            try await socket.receive()
        }
    }

    #if os(Linux)
        private func receive() async throws -> Message? {
            try await client.receive()
        }
    #else
        private func receive() async throws -> Message? {
            while true {
                if isClosed {
                    return nil
                }

                let message: URLSessionWebSocketTask.Message
                do {
                    message = try await withTaskCancellationHandler {
                        try await task.receive()
                    } onCancel: {
                        close(code: .goingAway)
                    }
                } catch {
                    if Task.isCancelled {
                        throw CancellationError()
                    }
                    if isClosed {
                        return nil
                    }
                    // The connection is lost, but its task can still be running for a moment.
                    localClose.withLock { $0 = $0 ?? .alreadyEnded }
                    throw error
                }

                switch message {
                    case let .string(text):
                        return .text(text)
                    case let .data(data):
                        return .data(data)
                    @unknown default:
                        // WebSocket frames carry text or binary data. Skip any other kind.
                        continue
                }
            }
        }

        private var isClosed: Bool {
            localClose.withLock { $0 != nil } || serverCloseCode != nil
        }

        /// The code of the server's close frame.
        private var serverCloseCode: URLSessionWebSocketTask.CloseCode? {
            let code = task.closeCode
            return code == .invalid ? nil : unknownServerCloseCode ?? code
        }

        /// The code of a close frame that `URLSession` does not know, such as 1013. It reports 1005
        /// and leaves the code in the first two bytes of the reason, which a frame without a code can't have.
        private var unknownServerCloseCode: URLSessionWebSocketTask.CloseCode? {
            guard task.closeCode == .noStatusReceived, let bytes = task.closeReason?.prefix(2), bytes.count == 2 else {
                return nil
            }
            return URLSessionWebSocketTask.CloseCode(rawValue: bytes.reduce(0) { $0 << 8 | Int($1) })
        }
    #endif
}

/// Waits for the first outcome of an operation, such as a pong, a timeout or cancellation.
///
/// The outcome can arrive before the wait starts, which then ends at once.
final class OutcomeWait: Sendable {
    private enum State {
        case idle
        case waiting(CheckedContinuation<Void, any Error>)
        case finished(Result<Void, any Error>)
    }

    private let state = Mutex(State.idle)

    /// Starts the operation unless the wait already finished, then waits.
    /// - parameter start: Starts the operation, which later calls ``finish(_:)``
    func wait(starting start: () -> Void) async throws {
        try await withCheckedThrowingContinuation { continuation in
            let result: Result<Void, any Error>? = state.withLock { state in
                if case let .finished(result) = state {
                    return result
                }
                state = .waiting(continuation)
                return nil
            }
            if let result {
                continuation.resume(with: result)
                return
            }
            start()
        }
    }

    /// Ends the wait with an error, or with success when there is none.
    func finish(_ error: any Error?) {
        finish(error.map { .failure($0) } ?? .success(()))
    }

    /// Ends the wait, unless it already ended.
    /// - returns: Whether this result ended the wait
    @discardableResult func finish(_ result: Result<Void, any Error>) -> Bool {
        let (isFirst, continuation) = state.withLock { state -> (Bool, CheckedContinuation<Void, any Error>?) in
            switch state {
                case .idle:
                    state = .finished(result)
                    return (true, nil)
                case let .waiting(continuation):
                    state = .finished(result)
                    return (true, continuation)
                case .finished:
                    return (false, nil)
            }
        }
        continuation?.resume(with: result)
        return isFirst
    }
}

public extension HttpClient {

    /// Opens a WebSocket connection.
    ///
    /// The method returns once the server accepts the WebSocket handshake. Use the result to
    /// send messages, and iterate it to receive them.
    ///
    /// - parameter request: The request, with a `ws` or `wss` URL. The handshake is always a `GET`
    ///   without a body.
    /// - returns: The open connection
    /// - throws: `ApiError.invalidStatusCode` with the response headers when the server answers
    ///   the handshake with a status other than `101`, `URLError.cancelled` when the calling task
    ///   is cancelled, or the error from request construction or the transfer.
    func webSocket(request: any URLRequestConvertible) async throws -> WebSocketConnection {
        let request = try request.buildRequest(baseUrl: nil, encoder: RoundTripSupport.makeJSONEncoder())
        return try await WebSocketConnection.open(request, on: sessionOwner)
    }
}

package extension WebSocketConnection {

    /// Opens a connection on a session and waits for the server to accept the handshake.
    ///
    /// The handshake is a `GET` without a body, as the protocol requires, whatever the request sets.
    ///
    /// - parameter request: The request
    /// - parameter owner: The owner of the session that runs the WebSocket task
    /// - throws: `ApiError.invalidStatusCode` with the response headers for a status other than
    ///   `101`, `URLError.cancelled` when the calling task is cancelled, or the transfer error.
    static func open(_ request: URLRequest, on owner: SessionOwner) async throws -> WebSocketConnection {
        var request = request
        request.httpMethod = "GET"
        request.httpBody = nil
        request.httpBodyStream = nil
        request.setValue(nil, forHTTPHeaderField: "Content-Length")
        request.setValue(nil, forHTTPHeaderField: "Transfer-Encoding")
        #if os(Linux)
            return try await WebSocketConnection(client: NIOWebSocketClient.connect(request, configuration: owner.withSession(\.configuration)))
        #else
            return try await openTask(request, on: owner)
        #endif
    }
}

#if !os(Linux)
    private extension WebSocketConnection {
        static func openTask(_ request: URLRequest, on owner: SessionOwner) async throws -> WebSocketConnection {
            let handshake = WebSocketHandshake()
            let task = try owner.withSession { session in
                let task = session.webSocketTask(with: request)
                // Before the session can be invalidated, which completes the task.
                task.delegate = handshake
                return task
            }

            try await withTaskCancellationHandler {
                try await handshake.wait {
                    task.resume()
                }
            } onCancel: {
                task.cancel()
            }

            let connection = WebSocketConnection(task: task)
            // The handshake can succeed just before the cancellation, which closes the connection.
            if Task.isCancelled {
                throw URLError(.cancelled)
            }
            return connection
        }
    }

    /// Reports the end of the handshake once: it succeeds, or the task completes first.
    final class WebSocketHandshake: NSObject, URLSessionWebSocketDelegate, Sendable {
        private let outcome = OutcomeWait()

        /// Starts the handshake and waits for it. A task that completed before throws at once.
        /// - parameter start: Resumes the task
        func wait(starting start: () -> Void) async throws {
            try await outcome.wait(starting: start)
        }

        func urlSession(_: URLSession, webSocketTask _: URLSessionWebSocketTask, didOpenWithProtocol _: String?) {
            outcome.finish(.success(()))
        }

        func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: any Error?) {
            if let response = task.response as? HTTPURLResponse, response.statusCode != 101 {
                outcome.finish(.failure(ApiError.invalidStatusCode(response.statusCode, ApiResponse(data: nil, response: response))))
            } else {
                outcome.finish(.failure(error ?? URLError(.badServerResponse)))
            }
        }
    }
#endif
