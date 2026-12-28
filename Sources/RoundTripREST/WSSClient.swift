#if canImport(Combine)
    import Combine
    import Foundation
    import os
    import RoundTrip

    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif
    #if canImport(UIKit)
        import UIKit
    #endif
    #if canImport(AppKit)
        import AppKit
    #endif

    /// A WebSocket client supporting lifecycle pings and configurable keep-alive.
    ///
    /// WebSocket state, events, tasks, and lifecycle notifications are isolated to the main actor.
    @available(*, deprecated, message: "Use RestClient.webSocket(request:), which returns a WebSocketConnection.")
    @MainActor public final class WSSClient: NSObject {

        /// The possible events for a websocket.
        public enum WSSEvent {
            /// The socket connected.
            case connected

            /// The socket disconnected with a close code.
            case disconnected(URLSessionWebSocketTask.CloseCode)

            /// Receiving a message failed.
            case failure(any Error)

            /// A ping completed.
            case pingSent

            /// A ping failed.
            case pingFailed(any Error)

            /// A message completed, identified by its correlation ID.
            case messageSent(UUID)

            /// A message failed, identified by its correlation ID.
            case messageFailed(UUID, any Error)

            /// A text message arrived.
            case textMessageReceived(String)

            /// A binary message arrived.
            case binaryMessageReceived(Data)

            /// A message with an unsupported type arrived.
            case unsupportedMessageReceived
        }

        /// The possible states for a websocket.
        public enum WSSState {
            /// The socket is connected.
            case connected

            /// The socket is disconnected with a close code.
            case disconnected(URLSessionWebSocketTask.CloseCode)

            /// Whether the state is ``connected``.
            public var isConnected: Bool {
                switch self {
                    case .connected:
                        true
                    case .disconnected:
                        false
                }
            }
        }

        /// The keep-alive configuration.
        public struct KeepAliveConfig {
            var enabled: Bool
            var delay: TimeInterval

            /// Creates a keep-alive configuration.
            public init(enabled: Bool = false, delay: TimeInterval = 30.0) {
                self.enabled = enabled
                self.delay = delay
            }
        }

        private static let logger = Logger(subsystem: "RoundTripREST", category: "WebSocket")
        private let task: URLSessionWebSocketTask

        /// The current connection state and its publisher.
        @Published public private(set) var state: WSSState = .disconnected(.normalClosure)

        /// Publishes connection, message, and ping events.
        public private(set) var event = PassthroughSubject<WSSEvent, Never>()
        private(set) var keepAliveConfig: KeepAliveConfig

        private var keepAliveCancellable: AnyCancellable?
        private var listenCancellable: AnyCancellable?
        private var isDisconnected = false
        private var foregroundNotificationCancellable: AnyCancellable?

        /// Creates a WebSocket client.
        /// - Parameters:
        ///   - wssTask: The WebSocket task.
        ///   - keepAlive: The keep-alive configuration.
        public init(
            task wssTask: URLSessionWebSocketTask,
            keepAlive: KeepAliveConfig = .init(enabled: false, delay: 30.0)
        ) {
            task = wssTask
            keepAliveConfig = keepAlive
            super.init()
            task.delegate = WeakWebSocketDelegate(client: self)
            observeApplicationLifecycle()
        }

        deinit {
            task.cancel()
        }

        private func observeApplicationLifecycle() {
            #if canImport(UIKit) && !os(watchOS)
                foregroundNotificationCancellable = Publishers.Merge(
                    NotificationCenter.default.publisher(for: UIScene.willEnterForegroundNotification),
                    NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)
                )
                .receive(on: RunLoop.main)
                .sink { @MainActor [weak self] _ in
                    self?.ping()
                }
            #elseif canImport(AppKit)
                foregroundNotificationCancellable = Publishers.Merge(
                    NotificationCenter.default.publisher(for: NSApplication.willBecomeActiveNotification),
                    NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)
                )
                .receive(on: RunLoop.main)
                .sink { @MainActor [weak self] _ in
                    self?.ping()
                }
            #endif
        }

        private func configureKeepAliveTimer() {
            stopKeepAlive()
            guard keepAliveConfig.enabled, keepAliveConfig.delay > 0 else {
                return
            }

            keepAliveCancellable = Timer.publish(
                every: keepAliveConfig.delay,
                on: .main,
                in: .default
            )
            .autoconnect()
            .sink { @MainActor [weak self] _ in
                self?.ping()
            }
        }

        private func stopKeepAlive() {
            keepAliveCancellable?.cancel()
            keepAliveCancellable = nil
        }

        private func stopListening() {
            listenCancellable?.cancel()
            listenCancellable = nil
        }

        /// Connects the websocket.
        ///
        /// A client connects once. Create another client to connect again after a disconnection.
        public func connect() {
            guard !state.isConnected, listenCancellable == nil else {
                return
            }
            task.resume()
            listen()
        }

        /// Disconnects the websocket.
        public func disconnect(
            code: URLSessionWebSocketTask.CloseCode = .normalClosure,
            reason: Data? = nil
        ) {
            if state.isConnected {
                task.cancel(with: code, reason: reason)
            } else {
                task.cancel()
            }
            isDisconnected = true
            stopKeepAlive()
            stopListening()
        }

        private func listen() {
            let listeningTask = Task { @MainActor [weak self, task] in
                while !Task.isCancelled {
                    do {
                        let message = try await task.receive()
                        try Task.checkCancellation()
                        self?.handle(message)
                    } catch is CancellationError {
                        break
                    } catch let error as URLError where error.code == .cancelled {
                        break
                    } catch where Task.isCancelled {
                        break
                    } catch {
                        Self.log(error)
                        self?.connectionFailed(error)
                        break
                    }
                }
            }
            listenCancellable = AnyCancellable {
                listeningTask.cancel()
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
                    Self.logger.debug("Received a text message")
                    event.send(.textMessageReceived(text))
                case let .data(binary):
                    Self.logger.debug("Received a binary message")
                    event.send(.binaryMessageReceived(binary))
                @unknown default:
                    Self.logger.debug("Received an unsupported message")
                    event.send(.unsupportedMessageReceived)
            }
        }

        private static func log(_ error: any Error) {
            logger.error("\(RoundTripSupport.logSummary(of: error), privacy: .public): \(String(describing: error), privacy: .private)")
        }
    }

    @available(*, deprecated)
    public extension WSSClient {

        /// Sends a ping.
        func ping() {
            guard state.isConnected else {
                return
            }

            task.sendPing { [weak self] error in
                Task { @MainActor [weak self] in
                    if let error {
                        Self.log(error)
                        Self.logger.debug("Ping failed")
                        self?.event.send(.pingFailed(error))
                    } else {
                        Self.logger.debug("Ping sent")
                        self?.event.send(.pingSent)
                    }
                }
            }
        }

        /// Sends a text message.
        ///
        /// Send after `connected`: a message sent while the client is not connected publishes `messageFailed`.
        /// - Parameters:
        ///   - uuid: The identifier used to correlate the resulting event.
        ///   - text: The text to send.
        func send(uuid: UUID = .init(), text: String) {
            send(uuid: uuid, message: .string(text))
        }

        /// Sends a binary message.
        ///
        /// Send after `connected`: a message sent while the client is not connected publishes `messageFailed`.
        /// - Parameters:
        ///   - uuid: The identifier used to correlate the resulting event.
        ///   - binary: The data to send.
        func send(uuid: UUID = .init(), binary: Data) {
            send(uuid: uuid, message: .data(binary))
        }

        private func send(uuid: UUID, message: URLSessionWebSocketTask.Message) {
            let completion: @Sendable (any Error?) -> Void = { [weak self] error in
                Task { @MainActor [weak self] in
                    if let error {
                        Self.log(error)
                        Self.logger.debug("Message send failed")
                        self?.event.send(.messageFailed(uuid, error))
                    } else {
                        Self.logger.debug("Message sent")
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
                Self.logger.debug("Connected")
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
                guard let self else {
                    return
                }
                state = .disconnected(closeCode)
                event.send(.disconnected(closeCode))
                stopKeepAlive()
                stopListening()
                Self.logger.debug("Disconnected with \(closeCode.rawValue)")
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
