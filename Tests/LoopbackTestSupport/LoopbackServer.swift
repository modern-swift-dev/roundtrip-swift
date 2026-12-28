// watchOS restricts listening sockets, so the loopback tests run on the other platforms.
#if !os(watchOS)
    import Foundation
    import Synchronization
    #if canImport(Glibc)
        import Glibc
    #elseif canImport(Musl)
        import Musl
    #elseif canImport(Darwin)
        import Darwin
    #endif

    /// A minimal HTTP/1.1 and WebSocket server on the loopback interface.
    ///
    /// It uses POSIX sockets, so the same tests run on Linux and Apple platforms. Each connection
    /// runs the handler on its own thread with blocking I/O, and closes when the handler returns,
    /// unless the handler responds with `keepsAlive`.
    package final class LoopbackServer: Sendable {
        package typealias Handler = @Sendable (LoopbackRequest, LoopbackConnection) throws -> Void

        package let port: UInt16
        private let listener: Int32
        private let state = Mutex(State())

        private struct State {
            var isStopped = false
            var connections: Set<Int32> = []
        }

        private init(listener: Int32, port: UInt16) {
            self.listener = listener
            self.port = port
        }

        deinit {
            stop()
        }

        /// Starts listening on a free loopback port.
        package static func start(handler: @escaping Handler) throws -> LoopbackServer {
            let (listener, address) = try listen(backlog: 16)
            let server = LoopbackServer(listener: listener, port: UInt16(bigEndian: address.sin_port))
            let accepting = Thread { [weak server] in
                while let server, let descriptor = server.accept() {
                    Thread {
                        server.serve(LoopbackConnection(descriptor: descriptor), handler: handler)
                    }.start()
                }
            }
            accepting.start()
            return server
        }

        /// Opens a listening socket on a free loopback port.
        fileprivate static func listen(backlog: Int32) throws -> (listener: Int32, address: sockaddr_in) {
            let listener = socket(AF_INET, socketStreamType, 0)
            guard listener >= 0 else {
                throw POSIXError.current
            }
            var address = sockaddr_in()
            #if canImport(Darwin)
                address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            #endif
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = 0
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0, startListening(listener, backlog) == 0 else {
                let error = POSIXError.current
                close(listener)
                throw error
            }
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getsockname(listener, $0, &length)
                }
            }
            return (listener, address)
        }

        /// A URL on this server.
        package func url(_ path: String, scheme: String = "http") -> URL {
            // swiftlint:disable:next force_unwrapping
            URL(string: "\(scheme)://127.0.0.1:\(port)\(path)")!
        }

        /// Stops accepting connections and closes the open ones.
        package func stop() {
            state.withLock { state in
                guard !state.isStopped else {
                    return
                }
                state.isStopped = true
                for connection in state.connections {
                    shutdown(connection, Self.shutdownBoth)
                }
            }
        }

        /// Waits for the next connection, polling so that `stop()` ends the wait.
        private func accept() -> Int32? {
            while !state.withLock(\.isStopped) {
                var descriptor = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
                guard poll(&descriptor, 1, 50) > 0 else {
                    continue
                }
                let connection = acceptConnection(listener)
                guard connection >= 0 else {
                    continue
                }
                let isTracked = state.withLock { state in
                    guard !state.isStopped else {
                        return false
                    }
                    state.connections.insert(connection)
                    return true
                }
                guard isTracked else {
                    close(connection)
                    return nil
                }
                return connection
            }
            close(listener)
            return nil
        }

        private func serve(_ connection: LoopbackConnection, handler: Handler) {
            defer {
                state.withLock { _ = $0.connections.remove(connection.descriptor) }
                close(connection.descriptor)
            }
            do {
                repeat {
                    guard let request = try connection.readRequest() else {
                        return
                    }
                    try handler(request, connection)
                } while connection.keepsAlive
            } catch {
                // The peer closed the connection, or the server stopped.
            }
        }

        private static let shutdownBoth = Int32(SHUT_RDWR)
        fileprivate static let socketStreamType = {
            #if canImport(Darwin)
                SOCK_STREAM
            #else
                Int32(SOCK_STREAM.rawValue)
            #endif
        }()
    }

    /// A loopback port on which connecting never completes, because the queue of its listener is full.
    package final class StalledPort: Sendable {
        package let port: UInt16
        private let descriptors: [Int32]

        package init() throws {
            let (listener, address) = try LoopbackServer.listen(backlog: 1)
            var descriptors = [listener]
            port = UInt16(bigEndian: address.sin_port)
            // Fill the queue until a connection waits.
            var isWaiting = false
            while !isWaiting, descriptors.count < 32 {
                let client = socket(AF_INET, LoopbackServer.socketStreamType, 0)
                descriptors.append(client)
                _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) | O_NONBLOCK)
                var address = address
                _ = withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                var connecting = pollfd(fd: client, events: Int16(POLLOUT), revents: 0)
                isWaiting = poll(&connecting, 1, 100) == 0
            }
            self.descriptors = descriptors
            guard isWaiting else {
                throw POSIXError(.EADDRNOTAVAIL)
            }
        }

        deinit {
            for descriptor in descriptors {
                close(descriptor)
            }
        }
    }

    /// `listen(2)`, which ``LoopbackServer/listen(backlog:)`` hides.
    private func startListening(_ descriptor: Int32, _ backlog: Int32) -> Int32 {
        listen(descriptor, backlog)
    }

    private func acceptConnection(_ listener: Int32) -> Int32 {
        let connection = accept(listener, nil, nil)
        #if canImport(Darwin)
            if connection >= 0 {
                var enabled: Int32 = 1
                setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
            }
        #endif
        return connection
    }

    /// The head and body of an HTTP request.
    package struct LoopbackRequest: Sendable {
        package let method: String
        package let path: String
        /// Header values by lowercased name.
        package let headers: [String: String]
        package let body: Data

        package func header(_ name: String) -> String? {
            headers[name.lowercased()]
        }
    }

    /// One client connection.
    ///
    /// Thread Safety: only the thread that runs the handler reads from it. Any thread can write,
    /// and a lock keeps each write whole.
    package final class LoopbackConnection: @unchecked Sendable {
        let descriptor: Int32
        private var buffer = Data()
        private let writeLock = NSLock()
        /// Whether the connection waits for another request once the handler returns.
        fileprivate private(set) var keepsAlive = false

        init(descriptor: Int32) {
            self.descriptor = descriptor
        }

        // MARK: HTTP

        /// Writes a complete response.
        /// - parameter keepsAlive: Whether the connection serves another request afterwards
        package func respond(status: Int, headers: [String: String] = [:], body: Data = Data(), keepsAlive: Bool = false) throws {
            self.keepsAlive = keepsAlive
            var headers = headers
            headers["Content-Length"] = "\(body.count)"
            headers["Connection"] = keepsAlive ? "keep-alive" : "close"
            // One write: on a kept connection, a second one would wait for the client to acknowledge the first.
            try write(Self.head(status: status, headers: headers) + body)
        }

        /// Writes the head of a response whose body ends when the connection closes.
        package func writeHead(status: Int, headers: [String: String]) throws {
            try write(Self.head(status: status, headers: headers))
        }

        private static func head(status: Int, headers: [String: String]) -> Data {
            var head = "HTTP/1.1 \(status) \(reason(for: status))\r\n"
            for (name, value) in headers {
                head += "\(name): \(value)\r\n"
            }
            head += "\r\n"
            return Data(head.utf8)
        }

        package func write(_ data: Data) throws {
            writeLock.lock()
            defer { writeLock.unlock() }
            try data.withUnsafeBytes { bytes in
                guard let baseAddress = bytes.baseAddress else {
                    return
                }
                var offset = 0
                while offset < bytes.count {
                    let sent = send(descriptor, baseAddress + offset, bytes.count - offset, Self.sendFlags)
                    guard sent > 0 else {
                        throw POSIXError.current
                    }
                    offset += sent
                }
            }
        }

        /// Waits until the client closes the connection, and discards what it sends.
        package func waitForClose() {
            while (try? fill()) == true {
                buffer.removeAll()
            }
        }

        fileprivate func readRequest() throws -> LoopbackRequest? {
            let separator = Data("\r\n\r\n".utf8)
            var headEnd = buffer.range(of: separator)
            while headEnd == nil {
                guard try fill() else {
                    return nil
                }
                headEnd = buffer.range(of: separator)
            }
            guard let headEnd else {
                return nil
            }
            let head = String(bytes: buffer[..<headEnd.lowerBound], encoding: .utf8) ?? ""
            buffer.removeSubrange(..<headEnd.upperBound)

            var lines = head.components(separatedBy: "\r\n")
            let requestLine = lines.removeFirst().split(separator: " ")
            var headers: [String: String] = [:]
            for line in lines {
                guard let colon = line.firstIndex(of: ":") else {
                    continue
                }
                let name = line[..<colon].lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[name] = value
            }
            let length = headers["content-length"].flatMap(Int.init) ?? 0
            let body = try read(count: length)
            return LoopbackRequest(
                method: requestLine.first.map(String.init) ?? "",
                path: requestLine.dropFirst().first.map(String.init) ?? "",
                headers: headers,
                body: body
            )
        }

        // MARK: WebSocket

        package enum Opcode: UInt8, Sendable {
            case text = 0x1
            case binary = 0x2
            case close = 0x8
            case ping = 0x9
            case pong = 0xA
        }

        package struct Frame: Sendable {
            package let opcode: Opcode
            package let payload: Data

            /// The code of a close frame.
            package var closeCode: UInt16? {
                guard opcode == .close, payload.count >= 2 else {
                    return nil
                }
                return UInt16(payload[payload.startIndex]) << 8 | UInt16(payload[payload.startIndex + 1])
            }
        }

        /// Completes the WebSocket handshake of a request.
        /// - parameter subprotocol: The subprotocol the server picks
        /// - parameter greeting: A text message to send in the same write as the handshake response
        package func acceptWebSocket(_ request: LoopbackRequest, subprotocol: String? = nil, greeting: String? = nil) throws {
            let key = request.header("Sec-WebSocket-Key") ?? ""
            let accept = Data(SHA1.hash(Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
            var response = Data("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n".utf8)
            if let subprotocol {
                response.append(Data("Sec-WebSocket-Protocol: \(subprotocol)\r\n".utf8))
            }
            response.append(Data("\r\n".utf8))
            if let greeting {
                response.append(Self.frame(.text, payload: Data(greeting.utf8)))
            }
            try write(response)
        }

        /// Reads the next frame. Returns `nil` when the connection closes.
        /// - parameter answersPings: Whether to answer pings instead of returning them
        package func readFrame(answersPings: Bool = true) throws -> Frame? {
            while true {
                guard let header = try? read(count: 2) else {
                    return nil
                }
                let opcodeValue = header[header.startIndex] & 0x0F
                var length = Int(header[header.startIndex + 1] & 0x7F)
                if length == 126 {
                    length = try read(count: 2).reduce(0) { $0 << 8 | Int($1) }
                } else if length == 127 {
                    length = try read(count: 8).reduce(0) { $0 << 8 | Int($1) }
                }
                let isMasked = header[header.startIndex + 1] & 0x80 != 0
                let mask = isMasked ? try read(count: 4) : Data()
                var payload = try read(count: length)
                if isMasked {
                    for index in payload.indices {
                        payload[index] ^= mask[mask.startIndex + (index - payload.startIndex) % 4]
                    }
                }
                guard let opcode = Opcode(rawValue: opcodeValue) else {
                    continue
                }
                if opcode == .ping, answersPings {
                    try writeFrame(.pong, payload: payload)
                    continue
                }
                return Frame(opcode: opcode, payload: payload)
            }
        }

        package func writeFrame(_ opcode: Opcode, payload: Data) throws {
            try write(Self.frame(opcode, payload: payload))
        }

        /// An unmasked final frame.
        private static func frame(_ opcode: Opcode, payload: Data) -> Data {
            var frame = Data([0x80 | opcode.rawValue])
            switch payload.count {
                case ..<126:
                    frame.append(UInt8(payload.count))
                case ..<65536:
                    frame.append(126)
                    frame.append(contentsOf: [UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)])
                default:
                    frame.append(127)
                    frame.append(contentsOf: (0 ..< 8).reversed().map { UInt8(truncatingIfNeeded: payload.count >> ($0 * 8)) })
            }
            frame.append(payload)
            return frame
        }

        package func writeText(_ text: String) throws {
            try writeFrame(.text, payload: Data(text.utf8))
        }

        package func writeClose(code: UInt16, reason: String = "") throws {
            var payload = Data([UInt8(code >> 8), UInt8(code & 0xFF)])
            payload.append(Data(reason.utf8))
            try writeFrame(.close, payload: payload)
        }

        // MARK: Reading

        private func read(count: Int) throws -> Data {
            while buffer.count < count {
                guard try fill() else {
                    throw POSIXError(.ECONNRESET)
                }
            }
            let data = buffer.prefix(count)
            buffer.removeFirst(count)
            return Data(data)
        }

        /// Reads more bytes into the buffer. Returns `false` when the connection closed.
        private func fill() throws -> Bool {
            var chunk = [UInt8](repeating: 0, count: 4096)
            let count = recv(descriptor, &chunk, chunk.count, 0)
            guard count > 0 else {
                return false
            }
            buffer.append(contentsOf: chunk[..<count])
            return true
        }

        private static func reason(for status: Int) -> String {
            switch status {
                case 101: "Switching Protocols"
                case 200: "OK"
                case 401: "Unauthorized"
                case 404: "Not Found"
                default: "Status"
            }
        }

        private static let sendFlags: Int32 = {
            #if canImport(Darwin)
                0
            #else
                Int32(MSG_NOSIGNAL)
            #endif
        }()
    }

    private extension POSIXError {
        static var current: POSIXError {
            POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// SHA-1, for the WebSocket handshake only.
    enum SHA1 {
        static func hash(_ message: Data) -> [UInt8] {
            var state: [UInt32] = [0x6745_2301, 0xEFCD_AB89, 0x98BA_DCFE, 0x1032_5476, 0xC3D2_E1F0]
            var bytes = [UInt8](message)
            let bitLength = UInt64(bytes.count) * 8
            bytes.append(0x80)
            while bytes.count % 64 != 56 {
                bytes.append(0)
            }
            bytes.append(contentsOf: (0 ..< 8).reversed().map { UInt8(truncatingIfNeeded: bitLength >> ($0 * 8)) })

            for chunkStart in stride(from: 0, to: bytes.count, by: 64) {
                var words = (0 ..< 16).map { index -> UInt32 in
                    let start = chunkStart + index * 4
                    return bytes[start ..< start + 4].reduce(0) { $0 << 8 | UInt32($1) }
                }
                for index in 16 ..< 80 {
                    let value = words[index - 3] ^ words[index - 8] ^ words[index - 14] ^ words[index - 16]
                    words.append(value << 1 | value >> 31)
                }
                var (a, b, c, d, e) = (state[0], state[1], state[2], state[3], state[4])
                for index in 0 ..< 80 {
                    let (f, k): (UInt32, UInt32) = switch index {
                        case 0 ..< 20: ((b & c) | (~b & d), 0x5A82_7999)
                        case 20 ..< 40: (b ^ c ^ d, 0x6ED9_EBA1)
                        case 40 ..< 60: ((b & c) | (b & d) | (c & d), 0x8F1B_BCDC)
                        default: (b ^ c ^ d, 0xCA62_C1D6)
                    }
                    let temp = (a << 5 | a >> 27) &+ f &+ e &+ k &+ words[index]
                    (e, d, c, b, a) = (d, c, b << 30 | b >> 2, a, temp)
                }
                state = zip(state, [a, b, c, d, e]).map { $0 &+ $1 }
            }
            return state.flatMap { word in (0 ..< 4).reversed().map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) } }
        }
    }
#endif
