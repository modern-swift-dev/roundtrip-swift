#if canImport(Combine)
    import Combine
    import Foundation
    import Synchronization

    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif

    /// HTTP client specifically designed for background upload/download operations that can continue
    /// when the app is in the background or terminated.
    ///
    /// Example:
    /// ```swift
    /// let client = BackgroundHttpClient(name: "background-transfers")
    /// let task = try client.download(urlRequest: request)
    /// ```
    ///
    /// Clients with the same name share one background session, which stays for the life of the process.
    /// Each of them receives the events of every transfer with that name, whichever client started it.
    /// An event that arrives while no client has the name goes to the next client that is created with it.
    /// Releasing a client does not cancel its transfers.
    ///
    /// Thread safety: the URL session is immutable after initialization, completion-handler access
    /// is protected by a mutex, and finished-task updates run on the main actor.
    public class BackgroundHttpClient: NSObject, @unchecked Sendable {

        /// A download that succeeded, published through ``BackgroundHttpClient/finishedTask``.
        public struct BackgroundTask: Sendable {
            /// The identifier of the background session: the `name` passed to the client's initializer.
            public let sessionId: String
            /// The identifier of the task, which is unique in the session and stays the same after a relaunch.
            public let taskIdentifier: Int
            /// The description that was given to the transfer when it started.
            public let taskDescription: String?
            /// The URL of the request the transfer started with.
            public let originalURL: URL
            /// The URL of the task's current request, which reflects redirects.
            public let requestURL: URL
            /// The downloaded file, in the `<bundle identifier>-cache/downloads` folder of the caches directory.
            /// It has a random name and the path extension of ``requestURL``. The client does not delete it.
            public let file: URL
        }

        /// An upload the server accepted with a `2xx` status.
        public struct BackgroundUpload: Sendable {
            /// The identifier of the background session: the `name` passed to the client's initializer.
            public let sessionId: String
            /// The identifier of the task, which is unique in the session and stays the same after a relaunch.
            public let taskIdentifier: Int
            /// The description that was given to the transfer when it started.
            public let taskDescription: String?
            /// The URL of the request the transfer started with.
            public let originalURL: URL
            /// The URL of the task's current request, which reflects redirects.
            public let requestURL: URL

            /// The response, whose data is the body, or `nil` when the server sent none.
            public let response: ApiResponse
        }

        /// A download or upload that did not succeed.
        public struct BackgroundFailure: Sendable {
            /// The identifier of the background session: the `name` passed to the client's initializer.
            public let sessionId: String
            /// The identifier of the task, which is unique in the session and stays the same after a relaunch.
            public let taskIdentifier: Int
            /// The description that was given to the transfer when it started.
            public let taskDescription: String?
            /// The URL of the request the transfer started with.
            public let originalURL: URL
            /// The URL of the task's current request, which reflects redirects.
            public let requestURL: URL

            /// `ApiError.invalidStatusCode` for a status outside `200..<300`, with the response and its body,
            /// `ApiError.fileSystemError` when a downloaded file cannot be saved, or the transfer error mapped
            /// to an `ApiError`.
            public let error: ApiError
        }

        /// A transfer that has not ended yet.
        public struct RunningTransfer: Sendable {
            /// The identifier of the background session: the `name` passed to the client's initializer.
            public let sessionId: String
            /// The identifier of the task, which is unique in the session and stays the same after a relaunch.
            public let taskIdentifier: Int
            /// The description that was given to the transfer when it started.
            public let taskDescription: String?
            /// The URL of the request the transfer started with.
            public let originalURL: URL
            /// The URL of the task's current request, which reflects redirects.
            public let requestURL: URL
            fileprivate let task: URLSessionTask

            /// Cancels the transfer. ``BackgroundHttpClient/failedTask`` reports `ApiError.cancelled`.
            public func cancel() {
                task.cancel()
            }
        }

        /// The session of this client's name.
        private let sharedSession: BackgroundSession

        /// The completion handler for background I/O.
        ///
        /// It is called once on the main actor, then cleared, when the system has reported the events of the
        /// session. A handler that is set after that is called at once. Clients with the same name share it,
        /// and it stays set when they are released.
        public var completionHandler: (@Sendable () -> Void)? {
            get {
                sharedSession.delegate.completionHandler
            }
            set {
                sharedSession.delegate.completionHandler = newValue
            }
        }

        /// The URL Session
        var session: URLSession {
            sharedSession.urlSession
        }

        /// The latest download that succeeded, with its file.
        @MainActor @Published public var finishedTask: BackgroundTask?

        /// The latest upload that succeeded.
        @MainActor @Published public var finishedUpload: BackgroundUpload?

        /// The latest transfer that failed, cancelled ones included.
        @MainActor @Published public var failedTask: BackgroundFailure?

        /// The Initializer
        ///
        /// The other parameters configure the session when the process creates the first client with this
        /// name. Later clients with the same name use that session, and their parameters have no effect.
        /// - parameter name: The name of the session
        /// - parameter timeoutForRequest: See `URLSessionConfiguration.timeoutForRequest`
        /// - parameter timeoutForResource: See `URLSessionConfiguration.timeoutForResource`. Defaults to
        ///   7 days, the system default: the system can hold a discretionary transfer back for hours.
        /// - parameter minimumTLSVersion: See `tls_protocol_version_t`
        /// - parameter maximumTLSVersion: See `tls_protocol_version_t`
        /// - parameter httpShouldUsePipelining: See `URLSessionConfiguration.httpShouldUsePipelining`
        /// - parameter allowsCellularAccess: See `URLSessionConfiguration.allowsCellularAccess`
        /// - parameter httpShouldSetCookies: See `URLSessionConfiguration.httpShouldSetCookies`
        /// - parameter waitsForConnectivity: See `URLSessionConfiguration.waitsForConnectivity`
        /// - parameter sessionSendsLaunchEvents: See `URLSessionConfiguration.sessionSendsLaunchEvents`
        /// - parameter isDiscretionary: See `URLSessionConfiguration.isDiscretionary`
        /// - parameter requestCachePolicy: See `URLSessionConfiguration.requestCachePolicy`
        /// - parameter urlCache: See `URLSessionConfiguration.urlCache`
        @MainActor public init(
            name: String,
            timeoutForRequest: TimeInterval = 1800.0,
            timeoutForResource: TimeInterval = 604_800.0,
            minimumTLSVersion: tls_protocol_version_t = .TLSv12,
            maximumTLSVersion: tls_protocol_version_t = .TLSv13,
            httpShouldUsePipelining: Bool = false,
            allowsCellularAccess: Bool = true,
            httpShouldSetCookies: Bool = true,
            waitsForConnectivity: Bool = true,
            sessionSendsLaunchEvents: Bool = true,
            isDiscretionary: Bool = true,
            requestCachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy,
            urlCache: URLCache = URLCache.shared
        ) {
            sharedSession = .named(name) {
                let configuration = URLSessionConfiguration.background(withIdentifier: name)
                configuration.tlsMinimumSupportedProtocolVersion = minimumTLSVersion
                configuration.tlsMaximumSupportedProtocolVersion = maximumTLSVersion
                configuration.timeoutIntervalForRequest = timeoutForRequest
                configuration.timeoutIntervalForResource = timeoutForResource
                configuration.httpShouldSetCookies = httpShouldSetCookies
                configuration.httpShouldUsePipelining = httpShouldUsePipelining
                configuration.requestCachePolicy = requestCachePolicy
                configuration.allowsCellularAccess = allowsCellularAccess
                configuration.sessionSendsLaunchEvents = sessionSendsLaunchEvents
                configuration.isDiscretionary = isDiscretionary
                configuration.urlCache = urlCache
                configuration.waitsForConnectivity = waitsForConnectivity
                return configuration
            }
            super.init()
            sharedSession.clients.attach(self)
        }

        @MainActor init(session: BackgroundSession) {
            sharedSession = session
            super.init()
            sharedSession.clients.attach(self)
        }

        @MainActor fileprivate func receive(_ event: BackgroundSessionDelegate.Event) {
            switch event {
                case let .downloaded(task):
                    finishedTask = task
                case let .uploaded(upload):
                    finishedUpload = upload
                case let .failed(failure):
                    failedTask = failure
            }
        }

        /// Download specified URL into a background session
        ///
        /// - parameter urlRequest: The URL request
        /// - parameter countOfBytesClientExpectsToSend: Byte size to send
        /// - parameter countOfBytesClientExpectsToReceive: Byte size to receive
        /// - parameter taskDescription: A text that identifies the transfer in its events and in
        ///   ``runningTransfers()``, also after a relaunch
        /// - returns: The URL Session Download Task
        /// - throws: `ApiError.invalidURL` unless the URL has an `http` or `https` scheme and a host, or an
        ///   error if the request cannot be built.
        public func download(
            urlRequest: any URLRequestConvertible,
            countOfBytesClientExpectsToSend: Int64 = NSURLSessionTransferSizeUnknown,
            countOfBytesClientExpectsToReceive: Int64 = NSURLSessionTransferSizeUnknown,
            taskDescription: String? = nil
        ) throws -> URLSessionDownloadTask {

            let request = try Self.buildRequest(urlRequest)
            let task = session.downloadTask(with: request)
            task.countOfBytesClientExpectsToSend = countOfBytesClientExpectsToSend
            task.countOfBytesClientExpectsToReceive = countOfBytesClientExpectsToReceive
            task.taskDescription = taskDescription
            task.resume()
            return task
        }

        /// Upload specified URL into a background session
        ///
        /// - parameter request: The URL Request
        /// - parameter file: The File to upload
        /// - parameter countOfBytesClientExpectsToSend: Byte size to send when the file size is unavailable
        /// - parameter countOfBytesClientExpectsToReceive: Byte size expected in the response
        /// - parameter taskDescription: A text that identifies the transfer in its events and in
        ///   ``runningTransfers()``, also after a relaunch
        /// - returns: The URL Session Upload Task
        /// - throws: `ApiError.fileNotFound` unless the file is readable and regular, `ApiError.invalidURL`
        ///   unless the URL has an `http` or `https` scheme and a host, or an error if the request cannot
        ///   be built.
        public func upload(
            request: any URLRequestConvertible,
            file: URL,
            countOfBytesClientExpectsToSend: Int64 = NSURLSessionTransferSizeUnknown,
            countOfBytesClientExpectsToReceive: Int64 = NSURLSessionTransferSizeUnknown,
            taskDescription: String? = nil
        ) throws -> URLSessionUploadTask {
            // The attributes of a symbolic link describe the link, not the file.
            let resolvedFile = file.resolvingSymlinksInPath()
            guard file.isFileURL, RoundTripSupport.isReadableFile(at: file) else {
                throw ApiError.fileNotFound(file)
            }

            let request = try Self.buildRequest(request)
            let size = RoundTripSupport.fileSize(at: resolvedFile)
            let task = session.uploadTask(with: request, fromFile: resolvedFile)
            task.countOfBytesClientExpectsToSend = size ?? countOfBytesClientExpectsToSend
            task.countOfBytesClientExpectsToReceive = countOfBytesClientExpectsToReceive
            task.taskDescription = taskDescription
            task.resume()
            return task
        }

        /// The transfers of the session that have not ended, whichever client or launch of the app started them.
        public func runningTransfers() async -> [RunningTransfer] {
            await session.allTasks.compactMap { task in
                guard task.state == .running || task.state == .suspended, let currentURL = task.currentRequest?.url else {
                    return nil
                }
                return RunningTransfer(
                    sessionId: sharedSession.delegate.name,
                    taskIdentifier: task.taskIdentifier,
                    taskDescription: task.taskDescription,
                    originalURL: task.originalRequest?.url ?? currentURL,
                    requestURL: currentURL,
                    task: task
                )
            }
        }

        /// Builds a request a background session can send. The session reports no usable error for others.
        private static func buildRequest(_ convertible: any URLRequestConvertible) throws -> URLRequest {
            let request = try convertible.buildRequest(baseUrl: nil, encoder: RoundTripSupport.makeJSONEncoder())
            guard let url = request.url,
                  ["http", "https"].contains(url.scheme?.lowercased()),
                  url.host()?.isEmpty == false else {
                throw ApiError.invalidURL
            }
            return request
        }
    }

    // MARK: - URLSessionDownloadDelegate
    extension BackgroundHttpClient: URLSessionDownloadDelegate {

        /// `URLSessionDownloadDelegate` requirement, forwarded to the private delegate of the client's session.
        ///
        /// That session calls its delegate, not this method. For a `2xx` status, the file at `location` is
        /// moved into the caches directory and published in ``finishedTask``, or ``failedTask`` is set when
        /// it cannot be moved. For other statuses, the file is kept as the body of the failure.
        public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            sharedSession.delegate.urlSession(session, downloadTask: downloadTask, didFinishDownloadingTo: location)
        }

        /// `URLSessionTaskDelegate` requirement, forwarded to the private delegate of the client's session.
        ///
        /// When debug logging is enabled, logs the status, method, path, response size and duration.
        /// The query is left out, because it can hold credentials.
        public func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            sharedSession.delegate.urlSession(session, task: task, didFinishCollecting: metrics)
        }

        /// `URLSessionDelegate` requirement, forwarded to the private delegate of the client's session.
        ///
        /// Calls ``completionHandler`` once on the main actor, then clears it. Without a handler, the next one
        /// that is set is called at once.
        public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
            sharedSession.delegate.urlSessionDidFinishEvents(forBackgroundURLSession: session)
        }
    }

    /// The URL session of a name, with the clients that receive its events.
    ///
    /// A process can have one background session per identifier. A session that replaces an invalidated one
    /// gets no events until the first one has ended, so a named session is never invalidated.
    struct BackgroundSession: Sendable {
        @MainActor private static var sessions: [String: Self] = [:]

        let urlSession: URLSession
        let delegate: BackgroundSessionDelegate
        let clients: BackgroundSessionClients

        /// The session of a name, created when the process has none yet.
        @MainActor static func named(_ name: String, configuration: () -> URLSessionConfiguration) -> Self {
            if let session = sessions[name] {
                return session
            }
            let session = Self(name: name, configuration: configuration())
            sessions[name] = session
            return session
        }

        @MainActor init(name: String, configuration: URLSessionConfiguration) {
            let clients = BackgroundSessionClients()
            let dispatchQueue = DispatchQueue(label: "background-http-client-dispatch-queue", qos: .utility)
            let operationQueue = OperationQueue()
            operationQueue.name = "background-http-client-operation-queue"
            operationQueue.underlyingQueue = dispatchQueue
            self.clients = clients
            delegate = BackgroundSessionDelegate(name: name) { event in
                Task { @MainActor in
                    clients.deliver(event)
                }
            }
            urlSession = URLSession(configuration: configuration, delegate: delegate, delegateQueue: operationQueue)
        }
    }

    /// The live clients of a session, which it does not retain.
    @MainActor final class BackgroundSessionClients {
        private struct WeakClient {
            weak var client: BackgroundHttpClient?
        }

        private var clients: [WeakClient] = []
        /// The events that arrived while there was no client.
        private var undelivered: [BackgroundSessionDelegate.Event] = []

        func attach(_ client: BackgroundHttpClient) {
            clients.removeAll { $0.client == nil }
            clients.append(WeakClient(client: client))
            let events = undelivered
            undelivered = []
            // Later, so that the creator of the client can subscribe to it first.
            Task {
                events.forEach(deliver)
            }
        }

        func deliver(_ event: BackgroundSessionDelegate.Event) {
            clients.removeAll { $0.client == nil }
            guard !clients.isEmpty else {
                undelivered.append(event)
                return
            }
            for client in clients {
                client.client?.receive(event)
            }
        }
    }

    /// Reports how the transfers of a session end.
    final class BackgroundSessionDelegate: NSObject, URLSessionDownloadDelegate, URLSessionDataDelegate {
        /// How a transfer ended.
        enum Event: Sendable {
            case downloaded(BackgroundHttpClient.BackgroundTask)
            case uploaded(BackgroundHttpClient.BackgroundUpload)
            case failed(BackgroundHttpClient.BackgroundFailure)
        }

        /// Where the session is in a round of background events.
        private enum Round {
            /// The system has more events to report. It calls the handler after the last one.
            case open(completionHandler: (@Sendable () -> Void)?)
            /// The system has reported all events, and there was no handler to call.
            case finished
        }

        let name: String
        private let round = Mutex(Round.open(completionHandler: nil))
        /// The response bodies of the uploads and failed downloads that have not ended, by task identifier.
        private let bodies = Mutex<[Int: Data]>([:])
        private let didFinish: @Sendable (Event) -> Void

        init(name: String, didFinish: @escaping @Sendable (Event) -> Void) {
            self.name = name
            self.didFinish = didFinish
        }

        var completionHandler: (@Sendable () -> Void)? {
            get {
                round.withLock { round in
                    guard case let .open(completionHandler) = round else {
                        return nil
                    }
                    return completionHandler
                }
            }
            set {
                let lateHandler: (@Sendable () -> Void)? = round.withLock { round in
                    switch round {
                        case .open:
                            round = .open(completionHandler: newValue)
                            return nil
                        case .finished:
                            guard let newValue else {
                                return nil
                            }
                            round = .open(completionHandler: nil)
                            return newValue
                    }
                }
                run(lateHandler)
            }
        }

        /// An event after the end of a round starts the next one, whose handler must wait for its end.
        private func openRound() {
            round.withLock { round in
                if case .finished = round {
                    round = .open(completionHandler: nil)
                }
            }
        }

        /// Why a transfer failed, or `nil` when it succeeded. `URLSession` reports no error for an
        /// HTTP error status.
        static func failure(error: any Error?, response: URLResponse?, body: Data? = nil) -> ApiError? {
            if let error {
                return error.asApiError
            }
            if let response = response as? HTTPURLResponse, !response.is2xx {
                return .invalidStatusCode(response.statusCode, ApiResponse(data: body, response: response))
            }
            return nil
        }

        func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            bodies.withLock { $0[dataTask.taskIdentifier, default: Data()].append(data) }
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            openRound()
            guard let currentURL = downloadTask.currentRequest?.url else {
                return
            }
            // `urlSession(_:task:didCompleteWithError:)` reports the failure, with the body.
            guard Self.failure(error: nil, response: downloadTask.response) == nil else {
                do {
                    let body = try Data(contentsOf: location, options: .mappedIfSafe)
                    bodies.withLock { $0[downloadTask.taskIdentifier] = body }
                } catch {
                    RoundTripSupport.log(error)
                }
                return
            }
            do {
                let newFile = try RoundTripSupport.downloadDirectory()
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension(currentURL.pathExtension)
                try FileManager.default.moveItem(at: location, to: newFile)
                didFinish(.downloaded(.init(
                    sessionId: name,
                    taskIdentifier: downloadTask.taskIdentifier,
                    taskDescription: downloadTask.taskDescription,
                    originalURL: downloadTask.originalRequest?.url ?? currentURL,
                    requestURL: currentURL,
                    file: newFile
                )))
            } catch {
                RoundTripSupport.log(error)
                didFinish(.failed(.init(
                    sessionId: name,
                    taskIdentifier: downloadTask.taskIdentifier,
                    taskDescription: downloadTask.taskDescription,
                    originalURL: downloadTask.originalRequest?.url ?? currentURL,
                    requestURL: currentURL,
                    error: .fileSystemError
                )))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: any Error?) {
            openRound()
            let body = bodies.withLock { $0.removeValue(forKey: task.taskIdentifier) }
            guard let currentURL = task.currentRequest?.url else {
                RoundTripSupport.log(error ?? URLError(.unknown), message: "Transfer \(task.taskIdentifier) of \(name) ended without a request")
                return
            }
            if let failure = Self.failure(error: error, response: task.response, body: body) {
                RoundTripSupport.log(failure, message: "\(task.currentRequest?.httpMethod ?? "??") \(currentURL.path)")
                didFinish(.failed(.init(
                    sessionId: name,
                    taskIdentifier: task.taskIdentifier,
                    taskDescription: task.taskDescription,
                    originalURL: task.originalRequest?.url ?? currentURL,
                    requestURL: currentURL,
                    error: failure
                )))
            } else if task is URLSessionUploadTask {
                didFinish(.uploaded(.init(
                    sessionId: name,
                    taskIdentifier: task.taskIdentifier,
                    taskDescription: task.taskDescription,
                    originalURL: task.originalRequest?.url ?? currentURL,
                    requestURL: currentURL,
                    response: ApiResponse(data: body, response: task.response)
                )))
            }
        }

        func urlSession(_: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            guard RoundTripSupport.isDebugLoggingEnabled else {
                return
            }
            if let request = task.currentRequest,
               let response = task.response as? HTTPURLResponse {

                let status = response.statusCode

                let timeInSeconds = metrics.taskInterval.duration
                let timeAsString = RoundTripSupport.shortDuration(timeInSeconds)

                let totalBytes = metrics.transactionMetrics.reduce(Int64(0)) { source, taskMetrics -> Int64 in
                    source + taskMetrics.countOfResponseBodyBytesReceived + taskMetrics.countOfResponseHeaderBytesReceived
                }

                let totalByteAsString = RoundTripSupport.byteCount(totalBytes)

                // The query is left out: it can hold credentials.
                let msg = "\(status) \(request.httpMethod ?? "???") \(request.url?.path ?? "/") - \(totalByteAsString) - \(timeAsString)"
                RoundTripSupport.logDebug("Incoming Http Response: \(msg)")
            }
        }

        func completeBackgroundEvents() {
            let completionHandler: (@Sendable () -> Void)? = round.withLock { round in
                guard case let .open(completionHandler?) = round else {
                    round = .finished
                    return nil
                }
                round = .open(completionHandler: nil)
                return completionHandler
            }
            run(completionHandler)
        }

        private func run(_ completionHandler: (@Sendable () -> Void)?) {
            guard let completionHandler else {
                return
            }
            Task { @MainActor in
                completionHandler()
            }
        }

        func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
            RoundTripSupport.logDebug("Background URL Session \(name) will complete background transfers")
            completeBackgroundEvents()
        }
    }

#endif
