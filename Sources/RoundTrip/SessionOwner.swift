import Foundation
import Synchronization

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Owns the session of a client, and creates its tasks.
///
/// `URLSession` ends the process when a task is created on an invalidated session. Creating tasks
/// and invalidating the session under one lock turns that into an error.
package final class SessionOwner: Sendable {

    private struct State {
        var session: URLSession
        var isInvalidated = false
        /// The async methods of `URLSession` that have not created their task yet.
        let creations = DispatchGroup()

        /// Invalidates the session, once no method is about to create a task on it.
        func invalidateSession(_ invalidate: @escaping @Sendable (URLSession) -> Void) {
            if creations.wait(timeout: .now()) == .success {
                invalidate(session)
            } else {
                creations.notify(queue: .global()) { [session] in
                    invalidate(session)
                }
            }
        }
    }

    private let state: Mutex<State>

    #if canImport(FoundationNetworking)
        /// Streams response bodies. It outlasts every session of this owner, so that invalidating the
        /// client does not end its open streams.
        let bodyStreams: BodyStreamSession

        package init(_ session: URLSession) {
            state = Mutex(State(session: session))
            bodyStreams = BodyStreamSession()
        }

        /// Creates tasks on a session that a type outside of RoundTrip owns.
        ///
        /// Owners of the same session share what must live as long as the session.
        package init(borrowing session: URLSession) {
            state = Mutex(State(session: session))
            bodyStreams = .shared(for: session)
        }
    #else
        package init(_ session: URLSession) {
            state = Mutex(State(session: session))
        }

        /// Creates tasks on a session that a type outside of RoundTrip owns.
        package convenience init(borrowing session: URLSession) {
            self.init(session)
        }
    #endif

    /// The current session, which may be invalidated. Create tasks with ``withSession(_:)`` instead.
    var session: URLSession {
        state.withLock(\.session)
    }

    /// Calls `body` with the session, which stays valid until `body` returns.
    /// - parameter body: Creates a task. It must not wait, or call this owner.
    /// - throws: `URLError.cancelled` when the session is invalidated, or the error of `body`.
    package func withSession<Output>(_ body: (URLSession) throws -> Output) throws -> Output {
        try state.withLock { state in
            guard !state.isInvalidated else {
                throw URLError(.cancelled)
            }
            return try body(state.session)
        }
    }

    #if !canImport(FoundationNetworking)
        /// Calls an async method of the session that creates a task, which no lock can cover.
        ///
        /// Invalidating waits until the task is created, and then cancels it.
        /// - parameter body: Calls the method, and passes it the task delegate.
        /// - throws: `URLError.cancelled` when the session is invalidated, or the error of `body`.
        package func withSession<Output>(_ body: (URLSession, any URLSessionTaskDelegate) async throws -> Output) async throws -> Output {
            let (session, creation) = try state.withLock { state in
                guard !state.isInvalidated else {
                    throw URLError(.cancelled)
                }
                return (state.session, TaskCreation(state.creations))
            }
            defer { creation.end() }
            return try await body(session, creation)
        }
    #endif

    /// Runs a task that reports to a completion handler, and cancels it with the calling task.
    /// - parameter makeTask: Creates the task. The task resumes the continuation once.
    /// - parameter onCreate: Called with the new task before it starts
    /// - throws: `URLError.cancelled` when the session is invalidated, or the error of the task.
    package func perform<Output: Sendable>(
        _ makeTask: (URLSession, CheckedContinuation<Output, any Error>) -> URLSessionTask,
        onCreate: (URLSessionTask) -> Void = { _ in }
    ) async throws -> Output {
        let taskReference = URLSessionTaskReference()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                do {
                    let task = try withSession { makeTask($0, continuation) }
                    taskReference.store(task)
                    onCreate(task)
                    task.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            taskReference.cancel()
        }
    }

    /// Loads a request.
    /// - throws: `URLError.cancelled` when the session is invalidated, or the transfer error.
    package func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await perform { session, continuation in
            session.dataTask(with: request) { data, response, error in
                continuation.resume(with: Self.result(data, response, error))
            }
        }
    }

    /// Uploads a file.
    /// - parameter progress: The parent of the task's progress. Its total grows by the size of the file.
    /// - throws: `ApiError.fileNotFound` when `file` is not a readable file, `URLError.cancelled` when
    ///   the session is invalidated, or the transfer error.
    package func upload(_ request: URLRequest, file: URL, progress: Progress?) async throws -> (Data, URLResponse) {
        guard RoundTripSupport.isReadableFile(at: file) else {
            throw ApiError.fileNotFound(file)
        }
        return try await perform { session, continuation in
            session.uploadTask(with: request, fromFile: file) { data, response, error in
                continuation.resume(with: Self.result(data, response, error))
            }
        } onCreate: { task in
            if let progress, let size = RoundTripSupport.fileSize(at: file) {
                progress.totalUnitCount += size
                progress.addChild(task.progress, withPendingUnitCount: size)
            }
        }
    }

    /// The outcome of a data or upload task.
    package static func result(_ data: Data?, _ response: URLResponse?, _ error: any Error?) -> Result<(Data, URLResponse), any Error> {
        if let error {
            return .failure(error)
        }
        guard let data, let response else {
            return .failure(URLError(.unknown))
        }
        return .success((data, response))
    }

    /// Invalidates the session and cancels its tasks.
    /// - parameter makeReplacement: Creates the session to use from now on, from the configuration of
    ///   the old one. Without a replacement, no task can be created anymore.
    package func invalidateAndCancel(makeReplacement: ((URLSessionConfiguration) -> URLSession)? = nil) {
        state.withLock { state in
            let configuration = state.session.configuration
            state.invalidateSession { $0.invalidateAndCancel() }
            if let makeReplacement {
                state = State(session: makeReplacement(configuration))
            } else {
                state.isInvalidated = true
            }
        }
    }

    /// Invalidates the session once its tasks have finished.
    package func finishTasksAndInvalidate() {
        state.withLock { state in
            state.invalidateSession { $0.finishTasksAndInvalidate() }
            state.isInvalidated = true
        }
    }
}

#if !canImport(FoundationNetworking)
    /// Holds back the invalidation of a session until `URLSession` has created a task.
    private final class TaskCreation: NSObject, URLSessionTaskDelegate, Sendable {
        private let group: Mutex<DispatchGroup?>

        init(_ group: DispatchGroup) {
            group.enter()
            self.group = Mutex(group)
        }

        /// The method can also throw without creating a task.
        func end() {
            group.withLock { group in
                group?.leave()
                group = nil
            }
        }

        func urlSession(_: URLSession, didCreateTask _: URLSessionTask) {
            end()
        }
    }
#endif
