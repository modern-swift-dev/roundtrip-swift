#if canImport(Combine)
    import Combine
    import Foundation

    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif

    /// A WebSocket client implementation supporting explicit connection control and keep-alive.
    /// Provides a Combine-based interface for WebSocket events.
    ///
    /// Example:
    /// ```swift
    /// let client = try httpClient.webSocketClient(request: wsRequest)
    /// client.event.sink { event in
    ///     // Handle WebSocket events
    /// }
    /// client.connect()
    /// ```
    ///
    /// WebSocket state, events, and task lifetimes are isolated to the main actor.
    @available(*, deprecated, message: "Use HttpClient.webSocket(request:), which returns a WebSocketConnection.")
    @MainActor public final class WSSClient: NSObject {

        /// The possible events for a websocket
        public enum WSSEvent {

            /// Connect
            case connected

            /// Disconnected with specified close code
            case disconnected(URLSessionWebSocketTask.CloseCode)

            /// A failure
            case failure(any Error)

            /// Successfully sent a ping
            case pingSent

            /// Failed to send ping
            case pingFailed(any Error)

            /// Successfully sent message
            case messageSent(UUID)

            /// Failed to send message
            case messageFailed(UUID, any Error)

            /// Text Message received
            case textMessageReceived(String)

            /// Binary message received
            case binaryMessageReceived(Data)

            /// Unsupported message type received
            case unsupportedMessageReceived
        }

        /// The possible events for a websocket
        public enum WSSState {

            /// Connect
            case connected

            /// Disconnected with specified close code
            case disconnected(URLSessionWebSocketTask.CloseCode)

            /// Whether the state is ``connected``.
            public var isConnected: Bool {
                switch self {
                    case .connected:
                        true
                    default:
                        false
                }
            }
        }

        /// The Keep Alive Configuration
        public struct KeepAliveConfig {

            /// Enabled?
            public var enabled: Bool

            /// Delay for the keep-alive
            public var delay: TimeInterval

            /// Initializer
            public init(enabled: Bool = false, delay: TimeInterval = 30.0) {
                self.enabled = enabled
                self.delay = delay
            }
        }

        /// The `URLSessionWebSocketTask`
        private let task: URLSessionWebSocketTask

        /// The current state of the web-socket
        @Published public private(set) var state: WSSState = .disconnected(.normalClosure)

        /// The events
        public private(set) var event: PassthroughSubject<WSSEvent, Never> = .init()

        /// THe Keep Alive Config
        public private(set) var keepAliveConfig: KeepAliveConfig

        /// The Keep Alive Cancellable
        private var keepAliveCancellable: AnyCancellable?

        /// Whether `disconnect()` was called
        private var isDisconnected = false

        /// The Listen Cancellable
        private var listenTask: Task<Void, Never>?

        /// Initializer
        /// - parameter wssTask: The WebSocket task
        /// - parameter keepAlive: The keep-alive timer configuration
        public init(task wssTask: URLSessionWebSocketTask, keepAlive: KeepAliveConfig = .init(enabled: false, delay: 30.0)) {
            task = wssTask
            keepAliveConfig = keepAlive
            super.init()
            task.delegate = WeakWebSocketDelegate(client: self)
        }

        deinit {
            listenTask?.cancel()
            task.cancel()
        }

        private func stopListening() {
            listenTask?.cancel()
            listenTask = nil
        }
    }

    // MARK: - Message Methods
    @available(*, deprecated)
    public extension WSSClient {

        private func configureKeepAliveTimer() {
            keepAliveCancellable?.cancel()
            keepAliveCancellable = nil
            if keepAliveConfig.enabled, keepAliveConfig.delay > 0.0 {
                keepAliveCancellable = Timer.publish(
                    every: keepAliveConfig.delay,
                    tolerance: nil,
                    on: RunLoop.main,
                    in: .default
                )
                .autoconnect()
                .receive(on: RunLoop.main)
                .sink(receiveValue: { [weak self] _ in
                    self?.ping()
                })
            }
        }

        private func stopKeepAlive() {
            keepAliveCancellable?.cancel()
            keepAliveCancellable = nil
        }
    }

    // MARK: - Message Methods
    @available(*, deprecated)
    public extension WSSClient {

        /// Connect the websocket
        ///
        /// A client connects once. Create another client to connect again after a disconnection.
        func connect() {
            guard !state.isConnected, listenTask == nil else {
                return
            }
            task.resume()
            listen()
        }

        /// Disconnect from the websocket
        func disconnect(code: URLSessionWebSocketTask.CloseCode = .normalClosure, reason: Data? = nil) {
            if state.isConnected {
                task.cancel(with: code, reason: reason)
            } else {
                task.cancel()
            }
            isDisconnected = true
            stopKeepAlive()
            stopListening()
        }

        /// Wait for the next full message
        private func listen() {
            listenTask = Task { @MainActor [weak self, task] in
                defer {
                    // A canceled listener may have already been replaced by connect().
                    if !Task.isCancelled {
                        self?.listenTask = nil
                    }
                }
                do {
                    while !Task.isCancelled {
                        let message = try await task.receive()
                        try Task.checkCancellation()
                        guard self != nil else {
                            return
                        }
                        self?.handle(message)
                    }
                } catch is CancellationError {
                    return
                } catch let error as URLError where error.code == .cancelled {
                    return
                } catch where Task.isCancelled {
                    return
                } catch {
                    self?.connectionFailed(error)
                }
            }
        }

        /// Records a connection that failed. `URLSession` calls `didCloseWith` only for a connection
        /// that ends with a close frame, so a lost connection ends here.
        private func connectionFailed(_ error: any Error) {
            // Receiving also fails after a close frame, which `didCloseWith` reports.
            guard task.closeCode == .invalid else {
                return
            }
            state = .disconnected(.abnormalClosure)
            stopKeepAlive()
            event.send(.failure(error))
        }

        private func handle(_ message: URLSessionWebSocketTask.Message) {
            switch message {
                case let .string(text):
                    event.send(.textMessageReceived(text))
                case let .data(binary):
                    event.send(.binaryMessageReceived(binary))
                @unknown default:
                    event.send(.unsupportedMessageReceived)
            }
        }
    }

    // MARK: - Message Methods
    @available(*, deprecated)
    public extension WSSClient {

        /// Send a ping
        func ping() {
            guard state.isConnected else {
                return
            }

            task.sendPing(pongReceiveHandler: { [weak self] error in
                Task { @MainActor [weak self] in
                    if let error {
                        self?.event.send(.pingFailed(error))
                    } else {
                        self?.event.send(.pingSent)
                    }
                }
            })
        }

        /// Send string data on the websocket
        ///
        /// Send after `connected`: a message sent while the client is not connected publishes `messageFailed`.
        /// - parameter uuid: The UUID for this message. More for debugging than actual function
        /// - parameter text: The text to send
        func send(uuid: UUID = .init(), text: String) {
            send(uuid: uuid, message: .string(text))
        }

        /// Send binary data on the websocket
        ///
        /// Send after `connected`: a message sent while the client is not connected publishes `messageFailed`.
        /// - parameter uuid: The UUID for this message. More for debugging than actual function
        /// - parameter binary: The binary data to send
        func send(uuid: UUID = .init(), binary: Data) {
            send(uuid: uuid, message: .data(binary))
        }

        private func send(uuid: UUID, message: URLSessionWebSocketTask.Message) {
            let completion: @Sendable (any Error?) -> Void = { [weak self] error in
                Task { @MainActor [weak self] in
                    if let error {
                        self?.event.send(.messageFailed(uuid, error))
                    } else {
                        self?.event.send(.messageSent(uuid))
                    }
                }
            }
            guard state.isConnected else {
                completion(POSIXError(.ENOTCONN))
                return
            }
            task.send(message, completionHandler: completion)
        }
    }

    // MARK: - URLSessionDelegate
    @available(*, deprecated)
    extension WSSClient: URLSessionWebSocketDelegate {

        /// `URLSessionWebSocketDelegate` requirement, called when the handshake succeeds.
        ///
        /// On the main actor, sets ``state`` to connected, publishes `connected` and starts the keep-alive
        /// timer. Nothing happens after `disconnect()`, or when the connection has already failed.
        public nonisolated func urlSession(
            _: URLSession,
            webSocketTask _: URLSessionWebSocketTask,
            didOpenWithProtocol _: String?
        ) {
            Task { @MainActor [weak self] in
                // The client can disconnect, or the connection fail, before this runs on the main actor.
                // A connection that already ended with a close frame still publishes both events.
                guard let self, !isDisconnected, task.state != .completed || task.closeCode != .invalid else {
                    return
                }
                state = .connected
                event.send(.connected)
                configureKeepAliveTimer()
            }
        }

        /// `URLSessionWebSocketDelegate` requirement, called when the connection ends with a close frame.
        ///
        /// On the main actor, sets ``state`` and publishes `disconnected` with the close code, then stops
        /// the keep-alive timer and receiving.
        public nonisolated func urlSession(
            _: URLSession,
            webSocketTask _: URLSessionWebSocketTask,
            didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
            reason _: Data?
        ) {
            Task { @MainActor [weak self] in
                self?.state = .disconnected(closeCode)
                self?.event.send(.disconnected(closeCode))
                self?.stopKeepAlive()
                self?.stopListening()
            }
        }
    }

    /// URLSession tasks retain their delegates, so the proxy must not retain the client.
    @available(*, deprecated)
    @MainActor private final class WeakWebSocketDelegate: NSObject, URLSessionWebSocketDelegate {
        private weak var client: WSSClient?

        init(client: WSSClient) {
            self.client = client
        }

        nonisolated func urlSession(
            _ session: URLSession,
            webSocketTask: URLSessionWebSocketTask,
            didOpenWithProtocol protocolName: String?
        ) {
            Task { @MainActor in
                client?.urlSession(session, webSocketTask: webSocketTask, didOpenWithProtocol: protocolName)
            }
        }

        nonisolated func urlSession(
            _ session: URLSession,
            webSocketTask: URLSessionWebSocketTask,
            didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
            reason: Data?
        ) {
            Task { @MainActor in
                client?.urlSession(session, webSocketTask: webSocketTask, didCloseWith: closeCode, reason: reason)
            }
        }
    }

#endif
