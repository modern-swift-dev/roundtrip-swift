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
        /// The running tasks of ``perform(_:onCreate:)``
        var performedTasks: Set<URLSessionTask> = []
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
        let downloads = BodyStreamSession(isConnectionLimited: true)

        package init(_ session: URLSession) {
            state = Mutex(State(session: session))
            bodyStreams = BodyStreamSession(isConnectionLimited: false)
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
        /// Invalidating waits until the task is created, and then cancels it. `URLSession` can miss that
        /// a task ended right after its creation, and its method then never returns. This one does.
        /// - parameter body: Calls the method, and passes it the task delegate.
        /// - throws: `URLError.cancelled` when the session is invalidated, or the error of `body`.
        package func withSession<Output: Sendable>(
            _ body: @escaping @Sendable (URLSession, any URLSessionTaskDelegate) async throws -> Output
        ) async throws -> Output {
            let (session, observer) = try state.withLock { state in
                guard !state.isInvalidated else {
                    throw URLError(.cancelled)
                }
                return (state.session, TaskObserver(state.creations))
            }
            let call = Task {
                defer { observer.callEnded() }
                return try await body(session, observer)
            }
            try await withTaskCancellationHandler {
                try await observer.outcome.wait {}
            } onCancel: {
                call.cancel()
            }
            return try await call.value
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
            var performedTask: URLSessionTask?
            defer {
                if let performedTask {
                    _ = state.withLock { $0.performedTasks.remove(performedTask) }
                }
            }
            return try await withCheckedThrowingContinuation { continuation in
                do {
                    let task = try createTask { makeTask($0, continuation) }
                    performedTask = task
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

    /// Creates a task that ``cancelOtherTasks()`` skips.
    private func createTask(_ makeTask: (URLSession) -> URLSessionTask) throws -> URLSessionTask {
        try state.withLock { state in
            guard !state.isInvalidated else {
                throw URLError(.cancelled)
            }
            let task = makeTask(state.session)
            state.performedTasks.insert(task)
            return task
        }
    }

    /// Cancels the tasks of the session, such as open streams, except those of ``perform(_:onCreate:)``.
    /// These follow the Swift task that waits for them.
    package func cancelOtherTasks() {
        session.getAllTasks { [self] tasks in
            let performedTasks = state.withLock(\.performedTasks)
            for task in tasks where !performedTasks.contains(task) {
                task.cancel()
            }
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
    /// - parameter progress: Follows the task. The caller finishes it.
    /// - throws: `ApiError.fileNotFound` when `file` is not a readable file, `URLError.cancelled` when
    ///   the session is invalidated, or the transfer error.
    package func upload(_ request: URLRequest, file: URL, progress: UploadProgress) async throws -> (Data, URLResponse) {
        guard RoundTripSupport.isReadableFile(at: file) else {
            throw ApiError.fileNotFound(file)
        }
        return try await perform { session, continuation in
            session.uploadTask(with: request, fromFile: file) { data, response, error in
                continuation.resume(with: Self.result(data, response, error))
            }
        } onCreate: { task in
            if let size = RoundTripSupport.fileSize(at: file) {
                progress.follow(task, size: size)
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
            // A download on Linux runs on another session.
            for task in state.performedTasks {
                task.cancel()
            }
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
    /// Follows the task that an async method of `URLSession` creates.
    ///
    /// It holds back the invalidation of the session until the task exists.
    private final class TaskObserver: NSObject, URLSessionTaskDelegate, Sendable {
        private let creation: Mutex<DispatchGroup?>

        /// Finishes when the method returns or throws, or when it missed the error of its task.
        let outcome = OutcomeWait()

        init(_ creations: DispatchGroup) {
            creations.enter()
            creation = Mutex(creations)
        }

        /// The method can also throw without creating a task.
        func callEnded() {
            creationEnded()
            outcome.finish(nil)
        }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            creationEnded()
            // The session calls its own delegate only when the task delegate lacks the method.
            (session.delegate as? any URLSessionTaskDelegate)?.urlSession?(session, didCreateTask: task)
        }

        /// The method keeps this callback to itself, except when it did not wait for the task yet.
        func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: any Error?) {
            if let error {
                outcome.finish(.failure(error))
            }
        }

        private func creationEnded() {
            creation.withLock { creation in
                creation?.leave()
                creation = nil
            }
        }
    }
#endif
