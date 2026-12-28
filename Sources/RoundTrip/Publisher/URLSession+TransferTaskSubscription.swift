#if canImport(Combine)
    import Combine
    import Foundation
    import Synchronization

    public extension URLSession {

        /// The subscription behind the upload and download task publishers
        ///
        /// Thread safety: a mutex protects state, and a recursive delivery lock serializes
        /// downstream calls with cancellation. The unchecked conformance covers Combine's
        /// reference-type protocol.
        final class TransferTaskSubscription<SubscriberType: Subscriber & Sendable>: Subscription, @unchecked Sendable where
            SubscriberType.Failure == any Error {

            /// A created task, and what it is worth in the parent progress. Without a unit
            /// count the task is not added to the parent progress.
            typealias Transfer = (task: URLSessionTask, pendingUnitCount: Int64?)

            private enum Phase: Equatable {
                case awaitingDemand
                case active
                case deliveringValue
                case terminated
            }

            private struct State {
                var subscriber: SubscriberType?
                /// Owns the request and its body, so it is released as soon as it is not needed.
                var makeTransfer: (@Sendable (TransferTaskSubscription) throws -> Transfer)?
                var task: URLSessionTask?
                var phase = Phase.awaitingDemand
            }

            private let state: Mutex<State>
            private let deliveryLock = NSRecursiveLock()
            private let progress: Progress?
            /// Identifies this subscription to Combine.
            public let combineIdentifier = CombineIdentifier()

            /// - parameter makeTransfer: Creates the task on the first demand. The task must report
            ///   its result to `complete(response:error:output:)` and hold the subscription weakly.
            ///   The subscriber receives an error thrown here.
            init(subscriber: SubscriberType, progress: Progress?, makeTransfer: @escaping @Sendable (TransferTaskSubscription) throws -> Transfer) {
                self.progress = progress
                state = Mutex(State(subscriber: subscriber, makeTransfer: makeTransfer))
            }

            /// Creates and starts the task on the first demand above zero. Later demands do nothing, because
            /// a transfer delivers one value.
            public func request(_ demand: Subscribers.Demand) {
                guard demand > 0 else {
                    return
                }

                let result = state.withLock { state -> Result<Transfer, any Error>? in
                    guard state.phase == .awaitingDemand, let makeTransfer = state.makeTransfer else {
                        return nil
                    }
                    state.phase = .active
                    state.makeTransfer = nil
                    let result = Result { try makeTransfer(self) }
                    state.task = try? result.get().task
                    return result
                }

                let transfer: Transfer
                switch result {
                    case nil:
                        return
                    case let .failure(error):
                        terminate(from: .active)?.receive(completion: .failure(error))
                        return
                    case let .success(created):
                        transfer = created
                }
                if let progress, let pendingUnitCount = transfer.pendingUnitCount {
                    progress.addChild(transfer.task.progress, withPendingUnitCount: pendingUnitCount)
                }
                transfer.task.resume()
            }

            /// Cancels the task and releases the subscriber, which receives nothing more.
            public func cancel() {
                deliveryLock.lock()
                let task = state.withLock { state -> URLSessionTask? in
                    let task = state.task
                    state = State(phase: .terminated)
                    return task
                }
                deliveryLock.unlock()
                task?.cancel()
            }

            /// Deliver the result of the task, unless the subscription was cancelled
            /// - parameter output: Creates the value to deliver. Not called after cancellation.
            func complete(response: URLResponse?, error: any Error?, output: (URLResponse) throws -> SubscriberType.Input) {
                deliveryLock.lock()
                defer {
                    deliveryLock.unlock()
                }
                guard state.withLock({ $0.phase == .active }) else {
                    return
                }

                do {
                    if let error {
                        throw error
                    }
                    guard let response else {
                        throw URLError(.badServerResponse)
                    }
                    let value = try output(response)
                    let subscriber = state.withLock { state in
                        state.phase = .deliveringValue
                        return state.subscriber
                    }
                    _ = subscriber?.receive(value)
                    // The subscriber may have cancelled while it received the value.
                    terminate(from: .deliveringValue)?.receive(completion: .finished)
                } catch {
                    terminate(from: .active)?.receive(completion: .failure(error))
                }
            }

            private func terminate(from phase: Phase) -> SubscriberType? {
                state.withLock { state in
                    guard state.phase == phase else {
                        return nil
                    }
                    let subscriber = state.subscriber
                    state = State(phase: .terminated)
                    return subscriber
                }
            }
        }
    }

#endif
