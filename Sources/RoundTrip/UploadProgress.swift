import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// The progress of one upload, however often a client sends it.
///
/// The parent gets one child per upload. The child never goes backwards, and reaches its end only
/// when ``finish()`` is called: a server can still reject a body that it has received completely.
///
/// Thread safety: a recursive lock protects the state, because an observer of the progress can run
/// while the lock is held.
package final class UploadProgress: @unchecked Sendable {
    /// Uploads that start together add to the total of the same parent, on any client.
    private static let parentLock = NSRecursiveLock()

    private let parent: Progress?
    private let lock = NSRecursiveLock()
    private var child: Progress?
    #if canImport(ObjectiveC)
        private var observation: NSKeyValueObservation?
    #endif

    /// - parameter parent: Its total grows by the size of the body, once.
    package init(parent: Progress?) {
        self.parent = parent
    }

    /// Follows a task that sends the body. Cancelling the parent cancels the task.
    /// - parameter size: The number of bytes in the body
    func follow(_ task: URLSessionTask, size: Int64) {
        guard let parent else {
            return
        }
        lock.withLock {
            let child = child ?? Self.addChild(to: parent, size: size)
            self.child = child
            // Worth nothing, because the bytes of a rejected attempt can't be taken back.
            child.addChild(task.progress, withPendingUnitCount: 0)
            // Tasks of FoundationNetworking report no progress, so there the upload only finishes.
            #if canImport(ObjectiveC)
                observation = task.progress.observe(\.fractionCompleted) { [weak self] progress, _ in
                    self?.update(fraction: progress.fractionCompleted)
                }
            #endif
        }
    }

    /// Completes the progress, once the client has the response it returns.
    package func finish() {
        lock.withLock {
            #if canImport(ObjectiveC)
                observation = nil
            #endif
            if let child {
                child.completedUnitCount = child.totalUnitCount
            }
        }
    }

    #if canImport(ObjectiveC)
        private func update(fraction: Double) {
            lock.withLock {
                guard let child, observation != nil else {
                    return
                }
                let sent = min(Int64(fraction * Double(child.totalUnitCount)), child.totalUnitCount - 1)
                if sent > child.completedUnitCount {
                    child.completedUnitCount = sent
                }
            }
        }
    #endif

    private static func addChild(to parent: Progress, size: Int64) -> Progress {
        // A child without units would never finish.
        let units = max(size, 1)
        let child = Progress.discreteProgress(totalUnitCount: units)
        parentLock.withLock {
            parent.totalUnitCount += units
            parent.addChild(child, withPendingUnitCount: units)
        }
        return child
    }
}
