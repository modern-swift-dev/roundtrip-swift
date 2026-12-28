#if canImport(Combine)
    import Combine
#endif
import Dispatch
import Foundation
import RoundTrip
import Synchronization
#if canImport(Security)
    import Security
#endif

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Network service implementation handling HTTP requests and responses
/// Supports background operations and provides detailed metrics
/// `URLSession`, `OperationQueue`, and the delegate's Combine subject are safe to
/// use from concurrent callers. All stored references are fixed during initialization.
public final class NetworkService: NSObject, NetworkServiceProtocol, @unchecked Sendable {
    private static let refreshCoordinator = AccessTokenRefreshCoordinator()

    /// The URL Session to be used
    public let session: URLSession

    private let sessionOwner: SessionOwner

    /// Retained for the session lifetime so its header publisher remains available.
    private let headerObserver: NetworkServiceDelegate

    /// The Operation Queue
    private let queue: OperationQueue

    private let accessTokenRefresher: any AccessTokenRefresher?

    private let lastReplacement = LastTokenReplacement()

    /// The requests in progress, those that wait for a token refresh included
    private let runningRequests = RunningRequests()

    private static func makeQueue() -> OperationQueue {
        let queue = OperationQueue()
        let rootName = Bundle.main.bundleIdentifier ?? "NetworkService"
        queue.name = "\(rootName).NetworkService"
        queue.qualityOfService = .default
        queue.underlyingQueue = DispatchQueue.global(qos: .default)
        // URLSession needs a serial queue to call its delegate in order.
        queue.maxConcurrentOperationCount = 1
        return queue
    }

    #if canImport(Combine)
        /// Publishers of http headers received by this session. Allowing
        /// to process global headers that can be sent by the back-end by any request
        /// such as `api-key-expires-at`
        public var httpHeaders: AnyPublisher<[AnyHashable: Any], Never> {
            headerObserver.httpHeaders.eraseToAnyPublisher()
        }
    #endif

    #if canImport(Security)
        /// Initializer
        /// - parameter configuration: The URL Configuration, defaults to `.default`
        /// - parameter serverTrustPolicy: How the session validates the server's certificate
        /// - parameter accessTokenRefresher: Provides a new access token when the server answers `401`
        public init(
            configuration: URLSessionConfiguration = .default,
            serverTrustPolicy: ServerTrustPolicy = .systemDefault,
            accessTokenRefresher: any AccessTokenRefresher? = nil
        ) {
            let queue = Self.makeQueue()
            let headerObserver = NetworkServiceDelegate(serverTrustPolicy: serverTrustPolicy)
            self.queue = queue
            self.headerObserver = headerObserver
            self.accessTokenRefresher = accessTokenRefresher
            session = URLSession(configuration: configuration, delegate: headerObserver, delegateQueue: queue)
            sessionOwner = SessionOwner(session)
            super.init()
        }
    #else
        /// Initializer
        ///
        /// Without the Security framework the session always uses the platform's standard
        /// certificate validation, so there is no server trust policy.
        /// - parameter configuration: The URL Configuration, defaults to `.default`
        /// - parameter accessTokenRefresher: Provides a new access token when the server answers `401`
        public init(
            configuration: URLSessionConfiguration = .default,
            accessTokenRefresher: any AccessTokenRefresher? = nil
        ) {
            let queue = Self.makeQueue()
            let headerObserver = NetworkServiceDelegate()
            self.queue = queue
            self.headerObserver = headerObserver
            self.accessTokenRefresher = accessTokenRefresher
            session = URLSession(configuration: configuration, delegate: headerObserver, delegateQueue: queue)
            sessionOwner = SessionOwner(session)
            super.init()
        }
    #endif

    /// Deinit
    deinit {
        sessionOwner.invalidateAndCancel()
        queue.cancelAllOperations()
    }

    /// Create a ApiResponse/ApiError for specified URL Request
    ///
    /// A `401` response to a request with a `Bearer` token is retried with a new token from the
    /// configured ``AccessTokenRefresher``. A request with an `httpBodyStream` can't be sent again, so
    /// its `401` is returned at once.
    /// - parameter request: The URL Request
    /// - returns: The repsonse
    public func execute(request: URLRequest) async throws -> ApiResponse {
        try await executeWithRefresh(request: request) { [self] request in
            try await executeWithoutRefresh(request: request)
        }
    }

    private func executeWithoutRefresh(request: URLRequest) async throws -> ApiResponse {
        do {
            let (data, response) = try await sessionOwner.data(for: request)
            return ApiResponse(data: data, response: response)
        } catch {
            throw error.asApiError
        }
    }

    /// Create a ApiResponse/ApiError Upload for specified URL Request
    /// - parameter request: The URL Request
    /// - parameter fileUrl: The File URL to upload
    /// - parameter timeout: The timeout delay for the upload
    /// - parameter progress: The progress indicator
    /// - returns: The actual response
    public func upload(
        request: URLRequest,
        fileUrl: URL,
        timeout: TimeInterval = 3600.0,
        progress: Progress?
    ) async throws -> ApiResponse {
        try await executeWithRefresh(request: request) { [self] request in
            try await uploadWithoutRefresh(
                request: request,
                fileUrl: fileUrl,
                timeout: timeout,
                progress: progress
            )
        }
    }

    private func uploadWithoutRefresh(
        request: URLRequest,
        fileUrl: URL,
        timeout: TimeInterval,
        progress: Progress?
    ) async throws -> ApiResponse {
        var uploadRequest = request
        uploadRequest.timeoutInterval = timeout

        do {
            let (data, response) = try await sessionOwner.upload(uploadRequest, file: fileUrl, progress: progress)
            return ApiResponse(data: data, response: response)
        } catch {
            throw error.asApiError
        }
    }

    /// Create a ApiResponse/ApiError Upload for specified URL Request and body
    /// - parameter request: The URL Request
    /// - parameter body: The Multipart Body to upload
    /// - parameter timeout: The timeout delay
    /// - parameter progress: The progress indicator
    /// - returns: The actual Response
    public func multiPartUpload(
        request: URLRequest,
        body: MultipartBody,
        timeout: TimeInterval = 3600.0,
        progress: Progress?
    ) async throws -> ApiResponse {
        defer {
            body.cleanup()
        }
        let fileURL = body.url
        return try await executeWithRefresh(request: request) { [self] request in
            try await uploadWithoutRefresh(
                request: request,
                fileUrl: fileURL,
                timeout: timeout,
                progress: progress
            )
        }
    }

    /// Download a file to the filesystem
    /// - parameter url: The url to download
    /// - parameter directory: The directory to save the file to.
    /// - parameter progress: The progress for the download
    /// - returns: The Local File URL for the resulting downloads
    /// - throws: ApiError for all network-related errors that may occurs
    public func download(url: URL, in directory: URL, progress: Progress?) async throws -> URL {
        try await runningRequests.run { [self] in
            try await downloadWithoutRefresh(url: url, in: directory, progress: progress)
        }
    }

    private func downloadWithoutRefresh(url: URL, in directory: URL, progress: Progress?) async throws -> URL {
        do {
            return try await sessionOwner.perform { session, continuation in
                session.downloadTask(with: URLRequest(url: url)) { tempUrl, response, error in

                    if let response = response as? HTTPURLResponse, response.statusCode != 200 {
                        continuation.resume(
                            throwing: ApiError.invalidStatusCode(
                                response.statusCode,
                                ApiResponse(data: tempUrl.flatMap { try? Data(contentsOf: $0) }, response: response)
                            )
                        )
                        return
                    }

                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }

                    if let tempUrl {
                        do {
                            let localUrl = directory
                                .appendingPathComponent(UUID().uuidString)
                                .appendingPathExtension(url.pathExtension)

                            try FileManager.default.moveItem(at: tempUrl, to: localUrl)
                            continuation.resume(returning: localUrl)
                            return
                        } catch {
                            continuation.resume(throwing: ApiError.responseDecodingFailed(nil, error))
                            return
                        }
                    }

                    continuation.resume(throwing: ApiError.unknown(nil))
                }
            } onCreate: { task in
                progress?.addChild(task.progress, withPendingUnitCount: 1)
            }
        } catch {
            throw error.asApiError
        }
    }

    /// Opens a server-sent events stream
    ///
    /// A `401` response to a request with a `Bearer` token refreshes the token through the
    /// configured ``AccessTokenRefresher`` and retries with the new token, as ``execute(request:)``
    /// does. The method returns once a successful response starts to arrive.
    /// - parameter request: The URL Request
    /// - parameter validStatusCode: HTTP status codes considered valid for this request
    /// - returns: The events of the response body
    public func serverSentEvents(request: URLRequest, validStatusCode: [Int]) async throws -> ServerSentEvents {
        try await runningRequests.run { [self] in
            try await openServerSentEvents(request: request, validStatusCode: validStatusCode)
        }
    }

    private func openServerSentEvents(request: URLRequest, validStatusCode: [Int]) async throws -> ServerSentEvents {
        var attempt = RequestAttempt(request: request)
        while true {
            let (bytes, response) = try await sessionOwner.serverSentEventBytes(for: attempt.request)
            if (response as? HTTPURLResponse)?.statusCode == 401 {
                do {
                    if let retry = try await retry(of: attempt) {
                        bytes.task.cancel()
                        attempt = retry
                        continue
                    }
                } catch {
                    bytes.task.cancel()
                    throw error
                }
            }
            return try await ServerSentEvents(bytes: bytes, response: response, validStatusCode: validStatusCode)
        }
    }

    /// Opens a WebSocket connection
    ///
    /// When the server answers `401` to a handshake with a `Bearer` token, the method refreshes
    /// the token through the configured ``AccessTokenRefresher`` and retries with the new
    /// token, as ``execute(request:)`` does. The method returns once the server accepts the handshake.
    /// - parameter request: The URL Request
    /// - returns: The open connection
    public func webSocket(request: URLRequest) async throws -> WebSocketConnection {
        try await runningRequests.run { [self] in
            try await openWebSocket(request: request)
        }
    }

    private func openWebSocket(request: URLRequest) async throws -> WebSocketConnection {
        var attempt = RequestAttempt(request: request)
        while true {
            do {
                return try await sessionOwner.openWebSocket(attempt.request)
            } catch let error as ApiError {
                guard case .invalidStatusCode(401, _) = error, let retry = try await retry(of: attempt) else {
                    throw error
                }
                attempt = retry
            }
        }
    }

    /// Cancels every request of this service, those that wait for a new access token included.
    ///
    /// They throw `ApiError.cancelled`. An open event stream throws `URLError.cancelled`, but stays open
    /// on Linux, as WebSocket connections do. Requests that start afterwards run normally. A token refresh
    /// that a request of another service waits for continues, and is cancelled otherwise.
    public func cancelAll() {
        cancelRequests()
        sessionOwner.cancelOtherTasks()
    }

    private func cancelRequests() {
        runningRequests.cancelAll()
        Self.refreshCoordinator.cancelUnawaitedRefreshes(of: lastReplacement)
    }

    /// Invalidates the session, which cancels all requests in progress. On Linux, event streams and
    /// WebSocket connections that are already open stay open.
    ///
    /// Afterwards, every method that starts a request throws `ApiError.cancelled`. So does a request
    /// that is waiting for a new access token.
    public func invalidate() {
        cancelRequests()
        sessionOwner.invalidateAndCancel()
    }

    #if canImport(Combine)
        /// Creates a WebSocket task.
        /// - throws: `ApiError.cancelled` when the service is invalidated.
        func webSocketTask(with request: URLRequest) throws -> URLSessionWebSocketTask {
            do {
                return try sessionOwner.withSession { $0.webSocketTask(with: request) }
            } catch {
                throw error.asApiError
            }
        }
    #endif

    private func executeWithRefresh(
        request: URLRequest,
        operation: @escaping @Sendable (URLRequest) async throws -> ApiResponse
    ) async throws -> ApiResponse {
        try await runningRequests.run { [self] in
            var attempt = RequestAttempt(request: request)
            while true {
                let response = try await operation(attempt.request)
                guard response.isUnauthorized, let retry = try await retry(of: attempt) else {
                    return response
                }
                attempt = retry
            }
        }
    }

    /// Replaces the token of a request that the server answered with `401`.
    /// - returns: The request to send next, or `nil` when the caller gets the `401`.
    private func retry(of attempt: RequestAttempt) async throws -> RequestAttempt? {
        guard attempt.remainingRetries > 0,
              let accessTokenRefresher,
              let failedAccessToken = attempt.request.replaceableBearerToken,
              let replacement = try await Self.refreshCoordinator.replacement(
                  for: failedAccessToken,
                  lastReplacement: lastReplacement,
                  refresher: accessTokenRefresher,
                  execute: { [self] request in
                      try await executeWithoutRefresh(request: request)
                  }
              ) else {
            return nil
        }

        var retry = attempt
        retry.request.bearerTokenAuthorization(replacement.accessToken)
        switch replacement {
            case .remembered:
                retry.remainingRetries -= 1
            case .refreshed:
                retry.remainingRetries = 0
        }
        return retry
    }
}

/// Runs the requests of a service, so that they can be cancelled together in any phase.
private final class RunningRequests: Sendable {
    private let cancellations = Mutex<[UUID: @Sendable () -> Void]>([:])

    /// Runs a request, and cancels it with the calling task.
    func run<Output: Sendable>(_ request: @escaping @Sendable () async throws -> Output) async throws -> Output {
        let id = UUID()
        let task = cancellations.withLock { cancellations in
            let task = Task { try await request() }
            cancellations[id] = { task.cancel() }
            return task
        }
        defer { cancellations.withLock { _ = $0.removeValue(forKey: id) } }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Cancels the requests in progress. Those that wait for a refresh no longer do when this returns.
    func cancelAll() {
        for cancel in cancellations.withLock(\.values) {
            cancel()
        }
    }
}

/// A request, and how often it can still be sent again after a `401`.
private struct RequestAttempt {
    var request: URLRequest

    /// A new token gets one retry. A remembered one may have expired since, which allows another.
    var remainingRetries = 2
}

private extension URLRequest {
    /// The `Bearer` token, when the request can be sent again with another one. A body stream was
    /// read by the first attempt.
    var replaceableBearerToken: String? {
        let scheme = "bearer "
        guard httpBodyStream == nil,
              let authorization = value(forHTTPHeaderField: "Authorization"),
              authorization.prefix(scheme.count).lowercased() == scheme else {
            return nil
        }
        return String(authorization.dropFirst(scheme.count))
    }
}

private extension ApiResponse {
    var isUnauthorized: Bool {
        statusCode == 401
    }
}

/// Where a replacement token comes from.
private enum AccessTokenReplacement {
    /// An earlier refresh of the same failed token
    case remembered(String)
    /// A refresh that the request waited for
    case refreshed(String)

    var accessToken: String {
        switch self {
            case let .remembered(accessToken),
                 let .refreshed(accessToken):
                accessToken
        }
    }
}

/// The last successful refresh of a service. It answers the requests that were sent with the old
/// token, and rejected after the refresh ended.
private final class LastTokenReplacement: Sendable {
    private let tokens = Mutex<(failed: String, new: String)?>(nil)

    func accessToken(after failedAccessToken: String) -> String? {
        tokens.withLock { $0?.failed == failedAccessToken ? $0?.new : nil }
    }

    func store(_ accessToken: String, after failedAccessToken: String) {
        tokens.withLock { $0 = (failedAccessToken, accessToken) }
    }
}

/// Shares a refresh between the requests that wait for the same token, across services.
private final class AccessTokenRefreshCoordinator: Sendable {
    private struct Key: Hashable, Sendable {
        let refresher: ObjectIdentifier
        let failedAccessToken: String
    }

    private struct Refresh {
        let id: UUID
        let task: Task<Void, Never>
        /// Of the services that share the refresh
        var lastReplacements: [LastTokenReplacement] = []
        var waiters: [UUID: CheckedContinuation<AccessTokenReplacement?, any Error>] = [:]
    }

    private let refreshes = Mutex<[Key: Refresh]>([:])

    /// Returns the remembered replacement of a failed token, or waits for a refresh of it.
    /// - parameter lastReplacement: Remembers the result for the calling service
    /// - throws: `ApiError.cancelled` when the calling task is cancelled, or the error of the refresher.
    func replacement(
        for failedAccessToken: String,
        lastReplacement: LastTokenReplacement,
        refresher: any AccessTokenRefresher,
        execute: @escaping NetworkRequestExecutor
    ) async throws -> AccessTokenReplacement? {
        let key = Key(refresher: ObjectIdentifier(refresher), failedAccessToken: failedAccessToken)
        let waiter = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let result = refreshes.withLock { refreshes -> Result<AccessTokenReplacement?, any Error>? in
                    guard !Task.isCancelled else {
                        return .failure(ApiError.cancelled)
                    }
                    if let accessToken = lastReplacement.accessToken(after: failedAccessToken) {
                        return .success(.remembered(accessToken))
                    }
                    var refresh = refreshes[key] ?? startRefresh(key: key, refresher: refresher, execute: execute)
                    refresh.waiters[waiter] = continuation
                    if !refresh.lastReplacements.contains(where: { $0 === lastReplacement }) {
                        refresh.lastReplacements.append(lastReplacement)
                    }
                    refreshes[key] = refresh
                    return nil
                }
                if let result {
                    continuation.resume(with: result)
                }
            }
        } onCancel: {
            let continuation = refreshes.withLock { $0[key]?.waiters.removeValue(forKey: waiter) }
            continuation?.resume(throwing: ApiError.cancelled)
        }
    }

    /// Cancels the refreshes that a service takes part in, and that no request waits for.
    func cancelUnawaitedRefreshes(of lastReplacement: LastTokenReplacement) {
        let unawaited = refreshes.withLock { refreshes in
            let unawaited = refreshes.filter { _, refresh in
                refresh.waiters.isEmpty && refresh.lastReplacements.contains { $0 === lastReplacement }
            }
            for key in unawaited.keys {
                refreshes[key] = nil
            }
            return unawaited.values
        }
        for refresh in unawaited {
            refresh.task.cancel()
        }
    }

    /// The refresh runs in its own task, so that cancelling the request that started it does not fail
    /// the other requests waiting for the same token.
    private func startRefresh(
        key: Key,
        refresher: any AccessTokenRefresher,
        execute: @escaping NetworkRequestExecutor
    ) -> Refresh {
        let id = UUID()
        let task = Task {
            let result: Result<String?, any Error>
            do {
                result = try await .success(refresher.refreshAccessToken(after: key.failedAccessToken, execute: execute))
            } catch {
                result = .failure(error)
            }
            finish(key: key, id: id, result: result)
        }
        return Refresh(id: id, task: task)
    }

    private func finish(key: Key, id: UUID, result: Result<String?, any Error>) {
        let finished = refreshes.withLock { refreshes -> Refresh? in
            // A cancelled refresh was removed, and another one may have started since.
            guard let refresh = refreshes[key], refresh.id == id else {
                return nil
            }
            refreshes[key] = nil
            // A refresher that returns the failed token has no new one yet, so ask it again next time.
            if case let .success(accessToken?) = result, accessToken != key.failedAccessToken {
                for lastReplacement in refresh.lastReplacements {
                    lastReplacement.store(accessToken, after: key.failedAccessToken)
                }
            }
            return refresh
        }
        for continuation in (finished?.waiters ?? [:]).values {
            continuation.resume(with: result.map { $0.map(AccessTokenReplacement.refreshed) })
        }
    }
}

/// Combine subjects serialize downstream delivery, so delegate callbacks may publish
/// headers from the URL session's operation queue.
public final class NetworkServiceDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    #if canImport(Security)
        private let serverTrustPolicy: ServerTrustPolicy
    #endif

    #if canImport(Combine)
        /// Response headers collected as URL session tasks finish.
        public let httpHeaders: PassthroughSubject<[AnyHashable: Any], Never> = .init()
    #endif

    #if canImport(Security)
        /// Creates a delegate using the requested server-trust behavior.
        public init(serverTrustPolicy: ServerTrustPolicy = .systemDefault) {
            self.serverTrustPolicy = serverTrustPolicy
        }
    #else
        /// Creates a delegate.
        override public init() {}
    #endif

    /// Follows a redirect. One that leaves the origin of the request drops the headers that can
    /// identify the app or its user, such as API keys and cookies.
    public func urlSession(
        _: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(request.redirected(from: task, response: response))
    }

    #if canImport(Combine)
        /// Log performance information for the application HTTP Request
        public func urlSession(_: URLSession, task: URLSessionTask, didFinishCollecting _: URLSessionTaskMetrics) {
            if let response = task.response as? HTTPURLResponse, !response.allHeaderFields.isEmpty {
                httpHeaders.send(response.allHeaderFields)
            }
        }
    #endif

    #if canImport(Security)
        /// Handles server-trust challenges according to ``ServerTrustPolicy``.
        public func urlSession(
            _: URLSession,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            guard serverTrustPolicy == .trustAllCertificates,
                  challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let serverTrust = challenge.protectionSpace.serverTrust else {
                completionHandler(.performDefaultHandling, nil)
                return
            }

            completionHandler(.useCredential, URLCredential(trust: serverTrust))
        }
    #endif
}
