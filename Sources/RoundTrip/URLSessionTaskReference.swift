import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Access to the task reference is protected by the lock. Cancellation can race
/// with URLSession task creation without exposing the mutable reference.
package final class URLSessionTaskReference: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var isCancelled = false

    package init() {}

    package func store(_ task: URLSessionTask) {
        lock.lock()
        self.task = task
        let shouldCancel = isCancelled
        lock.unlock()

        if shouldCancel {
            task.cancel()
        }
    }

    package func cancel() {
        lock.lock()
        isCancelled = true
        let task = task
        lock.unlock()
        task?.cancel()
    }
}
