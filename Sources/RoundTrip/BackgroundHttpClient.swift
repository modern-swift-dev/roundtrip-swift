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
    /// Thread safety: the URL session is immutable after initialization, completion-handler access
    /// is protected by a mutex, and finished-task updates run on the main actor.
    public class BackgroundHttpClient: NSObject, @unchecked Sendable {

        /// A download that succeeded, published through ``BackgroundHttpClient/finishedTask``.
        public struct BackgroundTask: Sendable {
            /// The identifier of the background session: the `name` passed to the client's initializer.
            public let sessionId: String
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
            /// The URL of the task's current request, which reflects redirects.
            public let requestURL: URL

            /// The status and headers of the response. A background session does not provide its body.
            public let response: ApiResponse
        }

        /// A download or upload that did not succeed.
        public struct BackgroundFailure: Sendable {
            /// The identifier of the background session: the `name` passed to the client's initializer.
            public let sessionId: String
            /// The URL of the task's current request, which reflects redirects.
            public let requestURL: URL

            /// `ApiError.invalidStatusCode` for a status outside `200..<300`, `ApiError.fileSystemError`
            /// when a downloaded file cannot be saved, or the transfer error mapped to an `ApiError`.
            public let error: ApiError
        }

        private var sessionEvents: BackgroundSessionDelegate!

        /// The completion handler for background I/O.
        public var completionHandler: (@Sendable () -> Void)? {
            get {
                sessionEvents.completionHandlerState.withLock { $0 }
            }
            set {
                sessionEvents.completionHandlerState.withLock { $0 = newValue }
            }
        }

        /// The URL Session
        private(set) var session: URLSession!

        /// The latest download that succeeded, with its file.
        @MainActor @Published public var finishedTask: BackgroundTask?

        /// The latest upload that succeeded.
        @MainActor @Published public var finishedUpload: BackgroundUpload?

        /// The latest transfer that failed, cancelled ones included.
        @MainActor @Published public var failedTask: BackgroundFailure?

        /// The dispatch queue for the cancellables
        private let httpClientQueue = DispatchQueue(label: "background-http-client-dispatch-queue", qos: .utility)

        /// The operation queue
        private lazy var operationQueue: OperationQueue = {
            let queue = OperationQueue()
            queue.name = "background-http-client-operation-queue"
            queue.underlyingQueue = httpClientQueue
            return queue
        }()

        /// The Initializer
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
            super.init()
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
            createSession(configuration: configuration)
        }

        @MainActor init(configuration: URLSessionConfiguration) {
            super.init()
            createSession(configuration: configuration)
        }

        private func createSession(configuration: URLSessionConfiguration) {
            sessionEvents = BackgroundSessionDelegate { [weak self] event in
                Task { @MainActor [weak self] in
                    switch event {
                        case let .downloaded(task):
                            self?.finishedTask = task
                        case let .uploaded(upload):
                            self?.finishedUpload = upload
                        case let .failed(failure):
                            self?.failedTask = failure
                    }
                }
            }
            session = URLSession(
                configuration: configuration,
                delegate: sessionEvents,
                delegateQueue: operationQueue
            )
        }

        deinit {
            // URLSession keeps the delegate alive until existing transfers and callbacks finish.
            session.finishTasksAndInvalidate()
        }

        /// Download specified URL into a background session
        ///
        /// - parameter urlRequest: The URL request
        /// - parameter countOfBytesClientExpectsToSend: Byte size to send
        /// - parameter countOfBytesClientExpectsToReceive: Byte size to receive
        /// - returns: The URL Session Download Task
        /// - throws: `ApiError.invalidURL` unless the URL has an `http` or `https` scheme and a host, or an
        ///   error if the request cannot be built.
        public func download(
            urlRequest: any URLRequestConvertible,
            countOfBytesClientExpectsToSend: Int64 = NSURLSessionTransferSizeUnknown,
            countOfBytesClientExpectsToReceive: Int64 = NSURLSessionTransferSizeUnknown
        ) throws -> URLSessionDownloadTask {

            let request = try Self.buildRequest(urlRequest)
            let task = session.downloadTask(with: request)
            task.countOfBytesClientExpectsToSend = countOfBytesClientExpectsToSend
            task.countOfBytesClientExpectsToReceive = countOfBytesClientExpectsToReceive
            task.resume()
            return task
        }

        /// Upload specified URL into a background session
        ///
        /// - parameter request: The URL Request
        /// - parameter file: The File to upload
        /// - parameter countOfBytesClientExpectsToSend: Byte size to send when the file size is unavailable
        /// - parameter countOfBytesClientExpectsToReceive: Byte size expected in the response
        /// - returns: The URL Session Upload Task
        /// - throws: `ApiError.fileNotFound` unless the file is readable and regular, `ApiError.invalidURL`
        ///   unless the URL has an `http` or `https` scheme and a host, or an error if the request cannot
        ///   be built.
        public func upload(
            request: any URLRequestConvertible,
            file: URL,
            countOfBytesClientExpectsToSend: Int64 = NSURLSessionTransferSizeUnknown,
            countOfBytesClientExpectsToReceive: Int64 = NSURLSessionTransferSizeUnknown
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
            task.resume()
            return task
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
        /// it cannot be moved. Other statuses are ignored here.
        public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            sessionEvents.urlSession(session, downloadTask: downloadTask, didFinishDownloadingTo: location)
        }

        /// `URLSessionTaskDelegate` requirement, forwarded to the private delegate of the client's session.
        ///
        /// When debug logging is enabled, logs the status, method, path, response size and duration.
        /// The query is left out, because it can hold credentials.
        public func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            sessionEvents.urlSession(session, task: task, didFinishCollecting: metrics)
        }

        /// `URLSessionDelegate` requirement, forwarded to the private delegate of the client's session.
        ///
        /// Calls ``completionHandler`` once on the main actor, then clears it.
        public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
            sessionEvents.urlSessionDidFinishEvents(forBackgroundURLSession: session)
        }
    }

    /// Retained by URLSession through graceful invalidation, independently of the client.
    final class BackgroundSessionDelegate: NSObject, URLSessionDownloadDelegate {
        /// How a transfer ended.
        enum Event: Sendable {
            case downloaded(BackgroundHttpClient.BackgroundTask)
            case uploaded(BackgroundHttpClient.BackgroundUpload)
            case failed(BackgroundHttpClient.BackgroundFailure)
        }

        let completionHandlerState = Mutex<(@Sendable () -> Void)?>(nil)
        private let didFinish: @Sendable (Event) -> Void

        init(didFinish: @escaping @Sendable (Event) -> Void) {
            self.didFinish = didFinish
        }

        /// Why a transfer failed, or `nil` when it succeeded. `URLSession` reports no error for an
        /// HTTP error status.
        static func failure(error: any Error?, response: URLResponse?) -> ApiError? {
            if let error {
                return error.asApiError
            }
            if let response = response as? HTTPURLResponse, !response.is2xx {
                return .invalidStatusCode(response.statusCode, ApiResponse(data: nil, response: response))
            }
            return nil
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            guard let identifier = session.configuration.identifier, let currentRequest = downloadTask.currentRequest, let currentURL = currentRequest.url else {
                return
            }
            // `urlSession(_:task:didCompleteWithError:)` reports the failure.
            guard Self.failure(error: nil, response: downloadTask.response) == nil else {
                return
            }
            do {
                let newFile = try RoundTripSupport.downloadDirectory()
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension(currentURL.pathExtension)
                try FileManager.default.moveItem(at: location, to: newFile)
                didFinish(.downloaded(.init(sessionId: identifier, requestURL: currentURL, file: newFile)))
            } catch {
                RoundTripSupport.log(error)
                didFinish(.failed(.init(sessionId: identifier, requestURL: currentURL, error: .fileSystemError)))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: any Error?) {
            guard let identifier = session.configuration.identifier, let currentURL = task.currentRequest?.url else {
                RoundTripSupport.log(
                    error ?? URLError(.unknown),
                    message: "Transfer \(task.taskIdentifier) of \(session.configuration.identifier ?? "a session without a name") ended without a request"
                )
                return
            }
            if let failure = Self.failure(error: error, response: task.response) {
                RoundTripSupport.log(failure, message: "\(task.currentRequest?.httpMethod ?? "??") \(currentURL.path)")
                didFinish(.failed(.init(sessionId: identifier, requestURL: currentURL, error: failure)))
            } else if task is URLSessionUploadTask {
                didFinish(.uploaded(.init(sessionId: identifier, requestURL: currentURL, response: ApiResponse(data: nil, response: task.response))))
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
            let completionHandler = completionHandlerState.withLock { handler in
                let completionHandler = handler
                handler = nil
                return completionHandler
            }
            guard let completionHandler else {
                return
            }
            Task { @MainActor in
                completionHandler()
            }
        }

        func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
            if let identifier = session.configuration.identifier {
                RoundTripSupport.logDebug("Background URL Session \(identifier) will complete background transfers")
            }
            completeBackgroundEvents()
        }
    }

#endif
