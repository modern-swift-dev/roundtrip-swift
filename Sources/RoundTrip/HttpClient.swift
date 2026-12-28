#if canImport(Combine)
    import Combine
#endif
import Foundation
import Synchronization

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// A full-featured HTTP client that supports request adaptation, progress tracking, and
/// various types of HTTP operations including data tasks, uploads, downloads and websockets.
///
/// Example:
/// ```swift
/// let client = HttpClient()
/// let response = try await client.execute(request: myRequest)
/// ```
///
public final class HttpClient: Sendable {

    private struct State {
        var session: URLSession
        let configuration: URLSessionConfiguration
    }

    private let state: Mutex<State>

    /// The operation queue
    private let operationQueue: OperationQueue

    /// Initializer
    /// - parameter configuration: Defaults to `default`
    public init(configuration: URLSessionConfiguration = .default) {
        let dispatchQueue = DispatchQueue(label: "http-client-dispatch-queue", qos: .default)
        let queue = OperationQueue()
        queue.name = "http-client-operation-queue"
        queue.underlyingQueue = dispatchQueue
        queue.qualityOfService = .background
        queue.maxConcurrentOperationCount = OperationQueue.defaultMaxConcurrentOperationCount
        operationQueue = queue
        let session = URLSession(configuration: configuration, delegate: HttpClientDelegate(), delegateQueue: queue)
        state = Mutex(State(session: session, configuration: configuration))
    }

    deinit {
        // A session retains its delegate until it is invalidated. Existing tasks still finish.
        state.withLock { $0.session.finishTasksAndInvalidate() }
    }

    func currentSession() -> URLSession {
        state.withLock { state in
            state.session
        }
    }

    #if canImport(Combine)
        /// Creates a WebSocket client for a request.
        /// - Parameters:
        ///   - request: The request used to create the WebSocket task.
        ///   - keepAlive: The optional keep-alive timer configuration.
        /// - Returns: A main-actor-isolated WebSocket client.
        @available(*, deprecated, message: "Use webSocket(request:), which returns a WebSocketConnection.")
        @MainActor public func webSocketClient(
            request: any URLRequestConvertible,
            keepAlive: WSSClient.KeepAliveConfig = .init(enabled: false, delay: 30.0)
        ) throws -> WSSClient {
            let request = try request.buildRequest(baseUrl: nil, encoder: RoundTripSupport.makeJSONEncoder())
            let task = currentSession().webSocketTask(with: request)
            return WSSClient(task: task, keepAlive: keepAlive)
        }
    #endif

    // MARK: - Execute
    /// Execute data task asynchronously
    /// - parameter request: The Request
    /// - returns: The api response
    /// - throws: An ApiError
    public func execute(request: any URLRequestConvertible) async throws -> ApiResponse {

        let request = try request.buildRequest(baseUrl: nil, encoder: RoundTripSupport.makeJSONEncoder())
        let rawResponse: (Data, URLResponse) = try await currentSession().data(for: request)
        return ApiResponse(data: rawResponse.0, response: rawResponse.1)
    }

    #if canImport(Combine)
        /// Executes a request as a publisher that emits one ``ApiResponse``.
        ///
        /// The status code is not checked.
        /// - parameter request: The request
        /// - returns: The publisher. Transfer errors arrive as `ApiError.unknown`, and a request
        ///   that cannot be built as `ApiError.requestEncodingFailed`.
        public func execute(request: any URLRequestConvertible) throws -> AnyPublisher<ApiResponse, ApiError> {
            do {

                let request = try request.buildRequest(baseUrl: nil, encoder: RoundTripSupport.makeJSONEncoder())
                return currentSession()
                    .dataTaskPublisher(for: request)
                    .map { tuple in
                        ApiResponse(data: tuple.data, response: tuple.response)
                    }
                    .mapError { original in
                        ApiError.unknown(original)
                    }
                    .handleEvents(receiveCompletion: { [self] in
                        logFailure($0)
                    }).eraseToAnyPublisher()
            } catch {
                return ApiError.requestEncodingFailed.fail()
            }
        }
    #endif

    // MARK: - Download
    #if canImport(Combine)
        /// Downloads a file as a publisher that emits one ``ApiResponse``, whose `file` is
        /// `destination`.
        ///
        /// The status code is not checked, so the body of an error response is saved too.
        /// - parameter request: The request
        /// - parameter destination: Where to move the file. The download fails when a file is
        ///   already there.
        /// - parameter progress: The parent of the task's progress
        /// - parameter pendingUnitCount: The units of `progress` that this download takes
        /// - returns: The publisher. Transfer and file errors arrive as `ApiError.unknown`, and a
        ///   request that cannot be built as `ApiError.requestEncodingFailed`.
        public func download(
            request: any URLRequestConvertible,
            destination: URL,
            progress: Progress? = nil,
            pendingUnitCount: Int64 = 1
        ) throws -> AnyPublisher<ApiResponse, ApiError> {
            do {
                return try currentSession().downloadTaskPublisher(
                    for: request,
                    destination: destination,
                    progress: progress,
                    pendingUnitCount: pendingUnitCount
                )
                .map { tuple in
                    ApiResponse(file: tuple.url, response: tuple.response)
                }
                .mapError { original in
                    ApiError.unknown(original)
                }
                .handleEvents(receiveCompletion: { [self] in
                    logFailure($0)
                }).eraseToAnyPublisher()
            } catch {
                return ApiError.requestEncodingFailed.fail()
            }
        }

        /// Logs the error of a publisher.
        ///
        /// Publishers capture the client to call this method. They create their task on subscription,
        /// so the client must not invalidate its session before that.
        private func logFailure(_ completion: Subscribers.Completion<ApiError>) {
            if case let .failure(error) = completion {
                RoundTripSupport.log(error)
            }
        }
    #endif

    /// Execute download task asynchronously
    /// - parameter request: The Request
    /// - parameter destination: The destination file URL
    /// - parameter progress: The parent progress object for the transfer, which counts as one unit
    /// - returns: The api response
    /// - throws: An error if request construction, transfer, validation, or file movement fails.
    public func download(request: any URLRequestConvertible, to destination: URL, progress: Progress? = nil) async throws -> ApiResponse {

        let request = try request.buildRequest(baseUrl: nil, encoder: RoundTripSupport.makeJSONEncoder())
        let taskReference = URLSessionTaskReference()
        let rawResponse: (URL, URLResponse) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = currentSession().downloadTask(with: request, completionHandler: { url, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }

                    guard let url, let response = response as? HTTPURLResponse else {
                        continuation.resume(throwing: URLError(.badServerResponse))
                        return
                    }

                    guard (200 ..< 300).contains(response.statusCode) else {
                        continuation.resume(throwing: ApiError.invalidStatusCode(response.statusCode))
                        return
                    }

                    do {
                        try FileManager.default.moveItem(at: url, to: destination)
                        continuation.resume(returning: (destination, response))
                    } catch {
                        do {
                            try FileManager.default.removeItem(at: url)
                        } catch {
                            RoundTripSupport.log(error)
                        }
                        continuation.resume(throwing: error)
                    }
                })
                taskReference.store(task)
                progress?.addChild(task.progress, withPendingUnitCount: 1)
                task.resume()
            }
        } onCancel: {
            taskReference.cancel()
        }
        return ApiResponse(file: destination, response: rawResponse.1)
    }

    /// Execute upload task asynchronously
    /// - parameter request: The Request
    /// - parameter data: The source data
    /// - parameter progress: The parent progress object for the transfer
    /// - returns: The api response
    /// - throws: An error if request construction or transfer fails.
    public func upload(request: any URLRequestConvertible, data: Data, progress: Progress? = nil) async throws -> ApiResponse {
        let request = try request.buildRequest(baseUrl: nil, encoder: RoundTripSupport.makeJSONEncoder())
        let taskReference = URLSessionTaskReference()
        let rawResponse: (Data, URLResponse) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = currentSession().uploadTask(with: request, from: data, completionHandler: { data, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }

                    if let data, let response {
                        continuation.resume(returning: (data, response))
                        return
                    }

                    continuation.resume(throwing: URLError(.unknown))
                })

                taskReference.store(task)
                if let progress {
                    progress.totalUnitCount += Int64(data.count)
                    progress.addChild(task.progress, withPendingUnitCount: Int64(data.count))
                }

                task.resume()
            }
        } onCancel: {
            taskReference.cancel()
        }

        return ApiResponse(data: rawResponse.0, response: rawResponse.1)
    }

    // MARK: - Multipart File Upload

    /// Execute upload task asynchronously
    /// - parameter request: The Request
    /// - parameter body: The multipart data
    /// - parameter progress: The parent progress object for the transfer
    /// - returns: The api response
    /// - throws: An error if body creation, request construction, or transfer fails.
    public func multiPartUpload(request: any URLRequestConvertible, body: any MultipartBodyConvertible, progress: Progress? = nil) async throws -> ApiResponse {
        let requestBody = try body.multiPartBody(encoder: RoundTripSupport.makeJSONEncoder())
        defer {
            requestBody.cleanup()
        }

        let request = try request.buildRequest(baseUrl: nil, encoder: RoundTripSupport.makeJSONEncoder())
        let converted = requestBody.apply(request)
        let source = requestBody.url
        let taskReference = URLSessionTaskReference()
        let rawResponse: (Data, URLResponse) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = currentSession().uploadTask(with: converted, fromFile: source, completionHandler: { data, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }

                    if let data, let response {
                        continuation.resume(returning: (data, response))
                        return
                    }

                    continuation.resume(throwing: URLError(.unknown))
                })

                taskReference.store(task)
                if let progress, let size = RoundTripSupport.fileSize(at: source) {
                    progress.totalUnitCount += size
                    progress.addChild(task.progress, withPendingUnitCount: size)
                }

                task.resume()
            }
        } onCancel: {
            taskReference.cancel()
        }

        return ApiResponse(data: rawResponse.0, response: rawResponse.1)
    }

    /// Execute upload task asynchronously
    /// - parameter request: The Request
    /// - parameter source: The source file
    /// - parameter progress: The parent progress object for the transfer
    /// - returns: The api response
    /// - throws: An error if request construction or transfer fails.
    public func fileUpload(request: any URLRequestConvertible, from source: URL, progress: Progress? = nil) async throws -> ApiResponse {
        let request = try request.buildRequest(baseUrl: nil, encoder: RoundTripSupport.makeJSONEncoder())
        let taskReference = URLSessionTaskReference()
        let rawResponse: (Data, URLResponse) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = currentSession().uploadTask(with: request, fromFile: source, completionHandler: { data, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }

                    if let data, let response {
                        continuation.resume(returning: (data, response))
                        return
                    }

                    continuation.resume(throwing: URLError(.unknown))
                })

                taskReference.store(task)
                if let progress, let size = RoundTripSupport.fileSize(at: source) {
                    progress.totalUnitCount += size
                    progress.addChild(task.progress, withPendingUnitCount: size)
                }

                task.resume()
            }
        } onCancel: {
            taskReference.cancel()
        }

        return ApiResponse(data: rawResponse.0, response: rawResponse.1)
    }

    // MARK: - Cancel
    /// Invalidate session, and recreate it. Effectively cancelling all http requests
    /// that are in progress
    public func invalidate(recreate: Bool = false) {
        state.withLock { state in
            state.session.invalidateAndCancel()
            if recreate {
                state.session = URLSession(
                    configuration: state.configuration,
                    delegate: HttpClientDelegate(),
                    delegateQueue: operationQueue
                )
            }
        }
    }
}

/// Thread Safety: @unchecked Sendable because this delegate has no mutable state.
/// It only logs errors and metrics from URLSession callbacks.
public class HttpClientDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {

    /// Logs the error of a failed task, with its method and path.
    public func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: any Error?) {
        if let error {
            let method = task.currentRequest?.httpMethod ?? "??"
            let url = task.currentRequest?.url?.path ?? "??"
            RoundTripSupport.log(error, message: "\(method) \(url)")
        }
    }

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

    // Log performance information for the application HTTP Request
    #if !os(Linux)
        /// When debug logging is enabled, logs the status, method, path, response size and duration.
        /// The query is left out, because it can hold credentials.
        public func urlSession(_: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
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
    #endif
}
