import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
    import Synchronization

    /// The bytes of a response body, delivered as they arrive.
    ///
    /// swift-corelibs-foundation has no `URLSession.AsyncBytes`, and it delivers body chunks only to
    /// a session delegate. The bodies of a client therefore stream on a ``BodyStreamSession``.
    ///
    /// Releasing the sequence and its iterators cancels the transfer, as `URLSession.AsyncBytes` does.
    /// Unlike that type, it can't make the server wait for a slow reader. It fails instead when more
    /// than ``ResponseBodyReceiver/maximumWaitingBytes`` wait.
    package struct ResponseBodyBytes: AsyncSequence, Sendable {
        package typealias Element = UInt8
        package typealias Failure = any Error

        private let transfer: Transfer

        /// The task that loads the body.
        package var task: URLSessionDataTask {
            transfer.task
        }

        fileprivate init(transfer: Transfer) {
            self.transfer = transfer
        }

        package func makeAsyncIterator() -> AsyncIterator {
            AsyncIterator(transfer: transfer)
        }

        /// Iterates the bytes of a body.
        package struct AsyncIterator: AsyncIteratorProtocol, Sendable {
            private let transfer: Transfer
            private var chunk = Data()
            private var index = 0

            fileprivate init(transfer: Transfer) {
                self.transfer = transfer
            }

            package mutating func next() async throws -> UInt8? {
                try await next(isolation: nil)
            }

            package mutating func next(isolation actor: isolated any Actor?) async throws -> UInt8? {
                while index == chunk.count {
                    // An iterator holds no position of its own, and keeping one would not be `Sendable`.
                    var chunks = transfer.receiver.chunks.makeAsyncIterator()
                    guard let next = try await chunks.next(isolation: actor) else {
                        // The chunk stream ends without an error when the iterating task is cancelled.
                        try Task.checkCancellation()
                        return nil
                    }
                    transfer.receiver.didRead(next)
                    chunk = next
                    index = 0
                }
                defer { index += 1 }
                return chunk[chunk.startIndex + index]
            }
        }
    }

    /// Owns a body transfer: cancels it when the last sequence or iterator is released.
    private final class Transfer: Sendable {
        let task: URLSessionDataTask
        let receiver: ResponseBodyReceiver

        init(task: URLSessionDataTask, receiver: ResponseBodyReceiver) {
            self.task = task
            self.receiver = receiver
        }

        deinit {
            task.cancel()
        }
    }

    /// A session that passes on the response bodies of a client as they arrive.
    ///
    /// FoundationNetworking aborts the process when it releases a session that holds an idle TLS
    /// connection. All streams of a client therefore share one session, and all its downloads another.
    /// Both live as long as the client. Releasing one lets its open transfers finish.
    package final class BodyStreamSession: Sendable {
        private let router = BodyStreamRouter()
        private let session = Mutex<URLSession?>(nil)
        private let isConnectionLimited: Bool

        /// - parameter isConnectionLimited: Whether the connection limit of the configuration applies.
        ///   A stream keeps its connection, so a limit of 6, the default, would block the seventh one.
        init(isConnectionLimited: Bool) {
            self.isConnectionLimited = isConnectionLimited
        }

        deinit {
            // A session retains its delegate until it is invalidated.
            session.withLock { $0?.finishTasksAndInvalidate() }
        }

        /// Creates a task that reports to `receiver`.
        /// - parameter configuration: The configuration of the client, which the first task sets.
        func task(
            for request: URLRequest,
            configuration: URLSessionConfiguration,
            receiver: any BodyReceiver
        ) -> URLSessionDataTask {
            let task = session.withLock { session in
                let current = session ?? makeSession(configuration)
                session = current
                return current.dataTask(with: request)
            }
            router.add(receiver, for: task)
            return task
        }

        private func makeSession(_ configuration: URLSessionConfiguration) -> URLSession {
            let copy = configuration.copy() as? URLSessionConfiguration ?? configuration
            if !isConnectionLimited {
                copy.httpMaximumConnectionsPerHost = 0
            }
            // With a cache, FoundationNetworking keeps each body in memory.
            copy.urlCache = nil
            return URLSession(configuration: copy, delegate: router, delegateQueue: nil)
        }

        // MARK: Sessions without a client

        private struct Entry {
            weak var session: URLSession?
            let streams: BodyStreamSession
        }

        private static let entries = Mutex<[Entry]>([])

        /// The stream session that goes with a session RoundTrip does not own. It lives at least as long.
        static func shared(for session: URLSession) -> BodyStreamSession {
            entries.withLock { entries in
                entries.removeAll { $0.session == nil }
                if let entry = entries.first(where: { $0.session === session }) {
                    return entry.streams
                }
                let streams = BodyStreamSession(isConnectionLimited: false)
                entries.append(Entry(session: session, streams: streams))
                return streams
            }
        }
    }

    /// Receives the callbacks of one task, one after the other.
    protocol BodyReceiver: Sendable {

        func receive(_ response: URLResponse)

        /// - returns: Whether to continue. If not, the task is cancelled.
        func receive(_ data: Data) -> Bool

        /// The last callback.
        func finish(_ error: any Error?)
    }

    /// Passes the callbacks of a session to the receiver of each task.
    private final class BodyStreamRouter: NSObject, URLSessionDataDelegate, Sendable {
        private let receivers = Mutex<[Int: any BodyReceiver]>([:])

        /// Call it before the task can report anything.
        func add(_ receiver: any BodyReceiver, for task: URLSessionTask) {
            receivers.withLock { $0[task.taskIdentifier] = receiver }
        }

        func urlSession(
            _: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(request.redirected(from: task, response: response))
        }

        func urlSession(
            _: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @Sendable @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            completionHandler(.allow)
            receivers.withLock { $0[dataTask.taskIdentifier] }?.receive(response)
        }

        func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            if receivers.withLock({ $0[dataTask.taskIdentifier] })?.receive(data) == false {
                dataTask.cancel()
            }
        }

        func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: any Error?) {
            receivers.withLock { $0.removeValue(forKey: task.taskIdentifier) }?.finish(error)
        }
    }

    /// Keeps the response and body of one task for a reader.
    final class ResponseBodyReceiver: BodyReceiver {
        private enum Head {
            case pending
            case awaited(CheckedContinuation<URLResponse, any Error>)
            case received(Result<URLResponse, any Error>)
        }

        /// The most bytes that may wait for the reader: 16 MiB.
        ///
        /// Pausing the transfer instead is not possible: resuming a task of FoundationNetworking sends
        /// the request again.
        static let maximumWaitingBytes = 16 << 20

        private let head = Mutex(Head.pending)
        private let waitingBytes = Atomic(0)
        private let continuation: AsyncThrowingStream<Data, any Error>.Continuation

        /// The body, as it arrives.
        let chunks: AsyncThrowingStream<Data, any Error>

        init() {
            (chunks, continuation) = AsyncThrowingStream.makeStream()
        }

        /// Waits for the response headers. Call it once.
        /// - throws: The error of a task that ended without them, even before this call.
        func response() async throws -> URLResponse {
            try await withCheckedThrowingContinuation { continuation in
                let result: Result<URLResponse, any Error>? = head.withLock { head in
                    if case let .received(result) = head {
                        return result
                    }
                    head = .awaited(continuation)
                    return nil
                }
                if let result {
                    continuation.resume(with: result)
                }
            }
        }

        func receive(_ response: URLResponse) {
            settle(.success(response))
        }

        /// Keeps data for the reader.
        /// - returns: Whether the reader keeps up. If not, the body ends with an error after this data.
        func receive(_ data: Data) -> Bool {
            let waiting = waitingBytes.add(data.count, ordering: .relaxed).newValue
            continuation.yield(data)
            guard waiting > Self.maximumWaitingBytes else {
                return true
            }
            continuation.finish(throwing: URLError(.dataLengthExceedsMaximum, userInfo: [
                NSLocalizedDescriptionKey: "The response body was read too slowly: more than 16 MiB were waiting."
            ]))
            return false
        }

        /// Makes room for more data.
        func didRead(_ data: Data) {
            waitingBytes.subtract(data.count, ordering: .relaxed)
        }

        func finish(_ error: any Error?) {
            settle(.failure(error ?? URLError(.badServerResponse)))
            continuation.finish(throwing: error)
        }

        private func settle(_ result: Result<URLResponse, any Error>) {
            let continuation: CheckedContinuation<URLResponse, any Error>? = head.withLock { head in
                switch head {
                    case .pending:
                        // The task ended before anyone waited for it.
                        head = .received(result)
                        return nil
                    case let .awaited(continuation):
                        head = .received(result)
                        return continuation
                    case .received:
                        return nil
                }
            }
            continuation?.resume(with: result)
        }
    }

    package extension SessionOwner {

        /// Loads a request and returns once the response headers arrive, with the body still loading.
        ///
        /// - parameter request: The request
        /// - returns: The body bytes and the response
        /// - throws: The transfer error, `URLError.cancelled` when the calling task is cancelled
        ///   before the headers arrive included.
        func responseBodyBytes(for request: URLRequest) async throws -> (ResponseBodyBytes, URLResponse) {
            let receiver = ResponseBodyReceiver()
            let task = try bodyStreams.task(for: request, configuration: withSession(\.configuration), receiver: receiver)
            let transfer = Transfer(task: task, receiver: receiver)

            let response = try await withTaskCancellationHandler {
                task.resume()
                return try await receiver.response()
            } onCancel: {
                task.cancel()
            }
            return (ResponseBodyBytes(transfer: transfer), response)
        }
    }

#else
    /// The bytes of a response body, delivered as they arrive.
    package typealias ResponseBodyBytes = URLSession.AsyncBytes

    package extension SessionOwner {

        /// Loads a request and returns once the response headers arrive, with the body still loading.
        func responseBodyBytes(for request: URLRequest) async throws -> (ResponseBodyBytes, URLResponse) {
            try await withSession { session, delegate in
                try await session.bytes(for: request, delegate: delegate)
            }
        }
    }
#endif
