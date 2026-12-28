// watchOS restricts listening sockets, so the loopback tests run on the other platforms.
#if !os(watchOS) && canImport(Combine)
    import Combine
    import Foundation
    import LoopbackTestSupport
    @testable import RoundTrip
    import Synchronization
    import Testing

    /// Waits on another thread have a limit, so that a test fails instead of hanging.
    private let waitLimit = DispatchTimeInterval.seconds(5)

    @Suite(.timeLimit(.minutes(1))) struct TransferPublisherTests {

        enum Transfer: CaseIterable {
            case dataUpload
            case fileUpload
            case download
            case clientRequest
            case clientDownload
        }

        @Test(arguments: Transfer.allCases)
        func `cancel does not wait for a value that is being delivered`(transfer: Transfer) throws {
            let fixture = try TransferFixture()
            defer { fixture.close() }
            let deliveryStarted = DispatchSemaphore(value: 0)
            let cancelReturned = DispatchSemaphore(value: 0)
            let subscriber = TransferSubscriber {
                deliveryStarted.signal()
                #expect(cancelReturned.wait(timeout: .now() + waitLimit) == .success)
            }
            try fixture.publisher(for: transfer).subscribe(subscriber)
            try #require(deliveryStarted.wait(timeout: .now() + waitLimit) == .success)

            subscriber.cancel()
            cancelReturned.signal()

            fixture.waitForCallbacks()
            #expect(subscriber.events == [.value])
        }

        @Test(arguments: Transfer.allCases)
        func `another publisher can cancel a merged transfer that is delivering`(transfer: Transfer) throws {
            let fixture = try TransferFixture()
            defer { fixture.close() }
            let transferDelivers = DispatchSemaphore(value: 0)
            let stopDelivers = DispatchSemaphore(value: 0)
            let stopReturned = DispatchSemaphore(value: 0)

            // This thread stays blocked in a deadlock, so it owns the subscription.
            Thread {
                let stop = PassthroughSubject<Void, any Error>()
                let cancellable = try? fixture.publisher(for: transfer)
                    .handleEvents(receiveOutput: {
                        transferDelivers.signal()
                        _ = stopDelivers.wait(timeout: .now() + waitLimit)
                    })
                    .merge(with: stop)
                    .handleEvents(receiveOutput: { stopDelivers.signal() })
                    .first()
                    .sink(receiveCompletion: { _ in }, receiveValue: {})
                _ = transferDelivers.wait(timeout: .now() + waitLimit)
                stop.send()
                stopReturned.signal()
                cancellable?.cancel()
            }.start()

            #expect(stopReturned.wait(timeout: .now() + waitLimit) == .success)
        }

        @Test(arguments: Transfer.allCases)
        func `a subscriber that does not store its subscription receives the result`(transfer: Transfer) throws {
            let fixture = try TransferFixture()
            defer { fixture.close() }
            let subscriber = TransferSubscriber()
            // `URLSession` autoreleases the task, which holds the subscription.
            try autoreleasepool {
                try fixture.publisher(for: transfer).subscribe(subscriber)
            }

            #expect(subscriber.completed.wait(timeout: .now() + waitLimit) == .success)

            #expect(subscriber.events == [.value, .finished])
            #expect(subscriber.isSubscriptionReleased())
        }

        @Test(arguments: Transfer.allCases)
        func `cancel releases a transfer in progress and delivers nothing`(transfer: Transfer) throws {
            let requestReceived = DispatchSemaphore(value: 0)
            let fixture = try TransferFixture { _, connection in
                requestReceived.signal()
                connection.waitForClose()
            }
            defer { fixture.close() }
            let subscriber = TransferSubscriber()
            // `URLSession` autoreleases the task, which holds the subscription.
            try autoreleasepool {
                try fixture.publisher(for: transfer).subscribe(subscriber)
            }
            try #require(requestReceived.wait(timeout: .now() + waitLimit) == .success)

            subscriber.cancel()

            #expect(subscriber.isSubscriptionReleased())
            fixture.waitForCallbacks()
            #expect(subscriber.events.isEmpty)
        }
    }

    private enum TransferEvent {
        case value
        case finished
        case failure
    }

    /// Records every event it is sent. Unlike `sink`, it does not hide the ones after a cancellation,
    /// and does not store its subscription.
    private final class TransferSubscriber: Subscriber, Sendable {
        private struct State {
            var events: [TransferEvent] = []
            /// The subscription, until it is released.
            var subscription: @Sendable () -> any Subscription? = { nil }
        }

        private let state = Mutex(State())
        private let onValue: @Sendable () -> Void
        let completed = DispatchSemaphore(value: 0)

        init(onValue: @escaping @Sendable () -> Void = {}) {
            self.onValue = onValue
        }

        var events: [TransferEvent] {
            state.withLock(\.events)
        }

        func cancel() {
            state.withLock(\.subscription)()?.cancel()
        }

        /// Waits for the release, which nothing announces.
        func isSubscriptionReleased() -> Bool {
            for _ in 0 ..< 500 where state.withLock(\.subscription)() != nil {
                Thread.sleep(forTimeInterval: 0.01)
            }
            return state.withLock(\.subscription)() == nil
        }

        func receive(subscription: any Subscription) {
            nonisolated(unsafe) weak let object = subscription as AnyObject
            state.withLock { $0.subscription = { object as? any Subscription } }
            subscription.request(.max(1))
        }

        func receive(_: Void) -> Subscribers.Demand {
            state.withLock { $0.events.append(.value) }
            onValue()
            return .none
        }

        func receive(completion: Subscribers.Completion<any Error>) {
            state.withLock { state in
                switch completion {
                    case .finished:
                        state.events.append(.finished)
                    case .failure:
                        state.events.append(.failure)
                }
            }
            completed.signal()
        }
    }

    /// A server that answers every request, and publishers that send one to it.
    private final class TransferFixture: Sendable {
        private let server: LoopbackServer
        /// Has its own queue, because the default one does not count callbacks as operations.
        private let session = URLSession(configuration: .ephemeral, delegate: nil, delegateQueue: OperationQueue())
        private let client = HttpClient(configuration: .ephemeral)
        private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("transfer-\(UUID())")

        init(handler: @escaping LoopbackServer.Handler = { try $1.respond(status: 200, body: Data("body".utf8)) }) throws {
            server = try LoopbackServer.start(handler: handler)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("upload".utf8).write(to: source)
        }

        private var source: URL {
            directory.appendingPathComponent("source")
        }

        func publisher(for transfer: TransferPublisherTests.Transfer) throws -> AnyPublisher<Void, any Error> {
            var request = URLRequest(url: server.url("/"))
            request.httpMethod = "POST"
            let destination = directory.appendingPathComponent("destination")
            switch transfer {
                case .dataUpload:
                    return try session.dataUploadTaskPublisher(for: request, data: Data("upload".utf8)).map { _ in }.eraseToAnyPublisher()
                case .fileUpload:
                    return try session.fileUploadTaskPublisher(for: request, file: source).map { _ in }.eraseToAnyPublisher()
                case .download:
                    return try session.downloadTaskPublisher(for: request, destination: destination).map { _ in }.eraseToAnyPublisher()
                case .clientRequest:
                    return try client.execute(request: request).map { _ in }.mapError { $0 }.eraseToAnyPublisher()
                case .clientDownload:
                    return try client.download(request: request, destination: destination).map { _ in }.mapError { $0 }.eraseToAnyPublisher()
            }
        }

        /// Waits until the sessions have returned from the callbacks they started.
        func waitForCallbacks() {
            session.delegateQueue.waitUntilAllOperationsAreFinished()
            client.sessionOwner.session.delegateQueue.waitUntilAllOperationsAreFinished()
        }

        func close() {
            session.invalidateAndCancel()
            client.invalidate()
            server.stop()
            try? FileManager.default.removeItem(at: directory)
        }
    }
#endif
