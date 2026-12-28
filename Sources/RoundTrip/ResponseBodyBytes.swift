import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
    import Synchronization

    /// The bytes of a response body, delivered as they arrive.
    ///
    /// swift-corelibs-foundation has no `URLSession.AsyncBytes`, and it delivers body chunks only to
    /// a session delegate. Each body therefore streams on its own session, made from the
    /// configuration of the session that was asked for it. The session ends with its transfer.
    ///
    /// Releasing the sequence and its iterators cancels the transfer, as `URLSession.AsyncBytes` does.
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
        package struct AsyncIterator: AsyncIteratorProtocol {
            private let transfer: Transfer
            private var chunks: AsyncThrowingStream<Data, any Error>.AsyncIterator
            private var chunk = Data()
            private var index = 0

            fileprivate init(transfer: Transfer) {
                self.transfer = transfer
                chunks = transfer.chunks.makeAsyncIterator()
            }

            package mutating func next() async throws -> UInt8? {
                try await next(isolation: nil)
            }

            package mutating func next(isolation actor: isolated any Actor?) async throws -> UInt8? {
                while index == chunk.count {
                    guard let next = try await chunks.next(isolation: actor) else {
                        // The chunk stream ends without an error when the iterating task is cancelled.
                        try Task.checkCancellation()
                        return nil
                    }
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
        let chunks: AsyncThrowingStream<Data, any Error>

        init(task: URLSessionDataTask, chunks: AsyncThrowingStream<Data, any Error>) {
            self.task = task
            self.chunks = chunks
        }

        deinit {
            task.cancel()
        }
    }

    /// Receives the callbacks of one body transfer on its own session.
    private final class ResponseBodyDelegate: NSObject, URLSessionDataDelegate, Sendable {
        private let response = Mutex<CheckedContinuation<URLResponse, any Error>?>(nil)
        private let chunks: AsyncThrowingStream<Data, any Error>.Continuation

        init(chunks: AsyncThrowingStream<Data, any Error>.Continuation) {
            self.chunks = chunks
        }

        func start(_ continuation: CheckedContinuation<URLResponse, any Error>) {
            response.withLock { $0 = continuation }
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
            dataTask _: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @Sendable @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            completionHandler(.allow)
            takeResponse()?.resume(returning: response)
        }

        func urlSession(_: URLSession, dataTask _: URLSessionDataTask, didReceive data: Data) {
            chunks.yield(data)
        }

        func urlSession(_ session: URLSession, task _: URLSessionTask, didCompleteWithError error: any Error?) {
            takeResponse()?.resume(throwing: error ?? URLError(.badServerResponse))
            chunks.finish(throwing: error)
            // A session retains its delegate until it is invalidated.
            session.finishTasksAndInvalidate()
        }

        private func takeResponse() -> CheckedContinuation<URLResponse, any Error>? {
            response.withLock { continuation in
                defer { continuation = nil }
                return continuation
            }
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
            let (chunks, chunksContinuation) = AsyncThrowingStream.makeStream(of: Data.self)
            let delegate = ResponseBodyDelegate(chunks: chunksContinuation)
            let configuration = try withSession(\.configuration)
            let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
            let task = session.dataTask(with: request)
            chunksContinuation.onTermination = { termination in
                if case .cancelled = termination {
                    task.cancel()
                }
            }
            let transfer = Transfer(task: task, chunks: chunks)

            let response = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    delegate.start(continuation)
                    task.resume()
                }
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
