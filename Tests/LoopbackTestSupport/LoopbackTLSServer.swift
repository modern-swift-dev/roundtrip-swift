#if os(Linux)
    import Foundation
    import NIOCore
    import NIOPosix
    import NIOSSL

    /// A ``LoopbackServer`` behind HTTPS.
    ///
    /// Each server has its own certificate, which the `openssl` command of the `swift` images creates.
    /// FoundationNetworking has no way to trust a certificate for one session or one process: libcurl
    /// reads only the system's trust store. The server therefore adds one file to
    /// `/etc/ssl/certs`, and removes it when it stops. The certificate is no authority, names only
    /// `127.0.0.1`, and expires after a day, and its key never outlives the start of the server.
    package final class LoopbackTLSServer: Sendable {
        /// Whether the tests can add a certificate to the trust store. CI must run them, so there a
        /// missing permission fails the tests instead of skipping them.
        package static let isSupported = access(trustStore, W_OK) == 0 || ProcessInfo.processInfo.environment["CI"] != nil

        private static let trustStore = "/etc/ssl/certs"

        private let server: LoopbackServer
        private let listener: any Channel
        private let trustedCertificate: URL

        private init(server: LoopbackServer, listener: any Channel, trustedCertificate: URL) {
            self.server = server
            self.listener = listener
            self.trustedCertificate = trustedCertificate
        }

        deinit {
            stop()
        }

        /// Starts listening on a free loopback port.
        package static func start(handler: @escaping LoopbackServer.Handler) throws -> LoopbackTLSServer {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("loopback-tls-\(UUID())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let certificate = directory.appendingPathComponent("certificate.pem").path
            let key = directory.appendingPathComponent("key.pem").path

            // libcurl finds a certificate by the hash of its subject, so each one has a subject of its own.
            try openssl(
                "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes", "-days", "1",
                "-subj", "/CN=RoundTrip test \(UUID())",
                "-addext", "subjectAltName=IP:127.0.0.1", "-addext", "basicConstraints=critical,CA:FALSE",
                "-keyout", key, "-out", certificate
            )
            let hash = try openssl("x509", "-noout", "-hash", "-in", certificate)
            let context = try NIOSSLContext(configuration: .makeServerConfiguration(
                certificateChain: NIOSSLCertificate.fromPEMFile(certificate).map { .certificate($0) },
                privateKey: .privateKey(NIOSSLPrivateKey(file: key, format: .pem))
            ))

            let server = try LoopbackServer.start(handler: handler)
            let listener = try ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .childChannelInitializer { client in
                    client.eventLoop.makeCompletedFuture {
                        try client.pipeline.syncOperations.addHandlers(NIOSSLServerHandler(context: context), Relay(to: server.port))
                    }
                }
                .bind(host: "127.0.0.1", port: 0)
                .wait()

            let trustedCertificate = URL(fileURLWithPath: trustStore).appendingPathComponent("\(hash).0")
            do {
                try FileManager.default.copyItem(atPath: certificate, toPath: trustedCertificate.path)
            } catch {
                try? listener.close().wait()
                throw error
            }
            return LoopbackTLSServer(server: server, listener: listener, trustedCertificate: trustedCertificate)
        }

        /// A URL on this server.
        package func url(_ path: String) -> URL {
            // swiftlint:disable:next force_unwrapping
            URL(string: "https://127.0.0.1:\(listener.localAddress!.port!)\(path)")!
        }

        /// Stops accepting connections, closes the open ones, and removes the certificate.
        package func stop() {
            listener.close(promise: nil)
            server.stop()
            try? FileManager.default.removeItem(at: trustedCertificate)
        }

        @discardableResult
        private static func openssl(_ arguments: String...) throws -> String {
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            process.arguments = arguments
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw POSIXError(.EIO)
            }
            return (String(bytes: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Connects to a local port, and passes on the bytes of both directions.
    private final class Relay: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer
        typealias OutboundOut = ByteBuffer

        private let port: UInt16
        private var peer: any Channel?
        /// What arrived before the connection to the port was open.
        private var pending: [ByteBuffer] = []

        init(to port: UInt16) {
            self.port = port
        }

        private init(from peer: any Channel) {
            port = 0
            self.peer = peer
        }

        func channelActive(context: ChannelHandlerContext) {
            context.fireChannelActive()
            guard peer == nil else {
                return
            }
            let client = context.channel
            let connection = ClientBootstrap(group: context.eventLoop)
                .channelInitializer { server in
                    server.eventLoop.makeCompletedFuture {
                        try server.pipeline.syncOperations.addHandler(Relay(from: client))
                    }
                }
                .connect(host: "127.0.0.1", port: Int(port))
            connection.assumeIsolated().whenComplete { result in
                switch result {
                    case let .success(server) where client.isActive:
                        self.peer = server
                        for data in self.pending {
                            server.writeAndFlush(data, promise: nil)
                        }
                        self.pending = []
                    case let .success(server):
                        server.close(promise: nil)
                    case .failure:
                        client.close(promise: nil)
                }
            }
        }

        func channelRead(context _: ChannelHandlerContext, data: NIOAny) {
            let data = unwrapInboundIn(data)
            if let peer {
                peer.writeAndFlush(data, promise: nil)
            } else {
                pending.append(data)
            }
        }

        func channelInactive(context: ChannelHandlerContext) {
            peer?.close(promise: nil)
            context.fireChannelInactive()
        }

        func errorCaught(context: ChannelHandlerContext, error _: any Error) {
            context.close(promise: nil)
        }
    }
#endif
