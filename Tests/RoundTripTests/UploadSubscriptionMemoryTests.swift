#if canImport(Combine)
    import Combine
    import Foundation
    @testable import RoundTrip
    import Synchronization
    import Testing

    struct UploadSubscriptionMemoryTests {
        @Test func `cancellation releases body while subscription is retained`() throws {
            let released = ReleaseFlag()
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            let request = URLRequest(url: try #require(URL(string: "https://example.com/upload")))
            let subscription = URLSession.DataUploadTaskSubscription(
                subscriber: MemoryTestSubscriber(),
                session: session,
                request: request,
                data: makeBody(released: released)
            )

            #expect(!released.value.withLock { $0 })
            subscription.cancel()
            #expect(released.value.withLock { $0 })
            withExtendedLifetime(subscription) {}
        }

        @Test func `completion releases body while subscription is retained`() throws {
            let released = ReleaseFlag()
            let session = DeferredUploadSession()
            defer { session.invalidateAndCancel() }
            let url = try #require(URL(string: "https://example.com/upload"))
            // The request takes the body as an autoreleased object.
            let subscription = autoreleasepool {
                let subscription = URLSession.DataUploadTaskSubscription(
                    subscriber: MemoryTestSubscriber(),
                    session: session,
                    request: URLRequest(url: url),
                    data: makeBody(released: released)
                )
                subscription.request(.max(1))
                session.complete(response: URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
                return subscription
            }

            #expect(released.value.withLock { $0 })
            withExtendedLifetime(subscription) {}
        }

        @Test(arguments: [TransferKind.dataUpload, .fileUpload, .download])
        func `cancellation releases request body`(kind: TransferKind) throws {
            let released = ReleaseFlag()
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            let url = try #require(URL(string: "https://example.com/transfer"))
            let subscription = makeSubscription(kind: kind, session: session, url: url, released: released)
            #expect(!released.value.withLock { $0 })
            subscription.cancel()
            #expect(released.value.withLock { $0 })
            withExtendedLifetime(subscription) {}
        }

        enum TransferKind: Sendable {
            case dataUpload
            case fileUpload
            case download
        }

        private func makeSubscription(kind: TransferKind, session: URLSession, url: URL, released: ReleaseFlag) -> any Subscription {
            var request = URLRequest(url: url)
            request.httpBody = makeBody(released: released)
            switch kind {
                case .dataUpload:
                    return URLSession.DataUploadTaskSubscription(subscriber: MemoryTestSubscriber(), session: session, request: request, data: Data())
                case .fileUpload:
                    return URLSession.FileUploadTaskSubscription(subscriber: MemoryTestSubscriber(), session: session, request: request, file: url)
                case .download:
                    return URLSession.DownloadTaskSubscription(subscriber: MemoryTestDownloadSubscriber(), sessionOwner: SessionOwner(session), request: request, destination: url)
            }
        }

        private func makeBody(released: ReleaseFlag) -> Data {
            let bytes = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 1)
            return Data(bytesNoCopy: bytes, count: 4096, deallocator: .custom { bytes, _ in
                bytes.deallocate()
                released.value.withLock { $0 = true }
            })
        }
    }

    /// Keeps only the completion handler of an upload. `URLSession` itself can keep the body for longer.
    private final class DeferredUploadSession: URLSession, @unchecked Sendable {
        private typealias Completion = @Sendable (Data?, URLResponse?, any Error?) -> Void

        private let backing = URLSession(configuration: .ephemeral)
        private let completion = Mutex<Completion?>(nil)

        override func invalidateAndCancel() {
            backing.invalidateAndCancel()
        }

        override func uploadTask(
            with request: URLRequest,
            from _: Data?,
            completionHandler: @escaping @Sendable (Data?, URLResponse?, any Error?) -> Void
        ) -> URLSessionUploadTask {
            completion.withLock { $0 = completionHandler }
            // A canceled task keeps this fixture independent of the network.
            let task = backing.uploadTask(with: request, from: Data())
            task.cancel()
            return task
        }

        func complete(response: URLResponse) {
            let completion = completion.withLock { completion in
                defer { completion = nil }
                return completion
            }
            completion?(Data(), response, nil)
        }
    }

    private final class ReleaseFlag: Sendable {
        let value = Mutex(false)
    }

    private final class MemoryTestDownloadSubscriber: Subscriber, Sendable {
        typealias Input = (url: URL, response: URLResponse)
        typealias Failure = any Error
        func receive(subscription: any Subscription) {}
        func receive(_ input: Input) -> Subscribers.Demand {
            .none
        }

        func receive(completion: Subscribers.Completion<any Error>) {}
    }

    private final class MemoryTestSubscriber: Subscriber, Sendable {
        typealias Input = (data: Data?, response: URLResponse)
        typealias Failure = any Error
        func receive(subscription: any Subscription) {}
        func receive(_ input: Input) -> Subscribers.Demand {
            .none
        }

        func receive(completion: Subscribers.Completion<any Error>) {}
    }
#endif
