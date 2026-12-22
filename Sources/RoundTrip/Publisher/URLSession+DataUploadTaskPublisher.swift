#if canImport(Combine)
    import Combine
    import Foundation

    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif

    public extension URLSession {

        /// Create a upload task publisher
        /// - parameter url: The URL for the upload
        /// - parameter data: The data to upload
        /// - parameter progress: The parent progress object to append the child to
        /// - returns: The Publisher
        func dataUploadTaskPublisher(for url: any URLRequestConvertible, data: Data, progress: Progress? = nil) throws -> URLSession.DataUploadTaskPublisher {
            let request = try url.buildRequest(baseUrl: nil, encoder: RoundTripSupport.makeJSONEncoder())
            return .init(request: request, data: data, session: self, progress: progress)
        }

        /// The Upload Task Publisher
        struct DataUploadTaskPublisher: Publisher {

            /// The response body and the response. The status code is not checked.
            public typealias Output = (data: Data?, response: URLResponse)
            /// The transport error, or `URLError(.badServerResponse)` when there is no response.
            public typealias Failure = any Error

            /// The bytes to upload.
            public let data: Data
            /// The request to send.
            public let request: URLRequest
            /// The session that runs the task.
            public let session: URLSession
            /// The parent of the task's progress. The task takes one unit per byte of ``data``; the parent's
            /// `totalUnitCount` is not changed.
            public let progress: Progress?

            /// Creates a publisher. No task starts until a subscriber requests a value.
            public init(request: URLRequest, data: Data, session: URLSession, progress: Progress? = nil) {
                self.request = request
                self.session = session
                self.data = data
                self.progress = progress
            }

            /// Gives the subscriber a subscription. Each subscriber starts its own upload.
            public func receive<S: Subscriber & Sendable>(subscriber: S) where DataUploadTaskPublisher.Failure == S.Failure,
                DataUploadTaskPublisher.Output == S.Input {
                let subscription = DataUploadTaskSubscription(
                    subscriber: subscriber,
                    session: session,
                    request: request,
                    data: data,
                    progress: progress
                )
                subscriber.receive(subscription: subscription)
            }
        }

        /// The Upload Task Subscription
        typealias DataUploadTaskSubscription<SubscriberType: Subscriber & Sendable> = TransferTaskSubscription<SubscriberType> where
            SubscriberType.Input == (data: Data?, response: URLResponse),
            SubscriberType.Failure == any Error
    }

    extension URLSession.TransferTaskSubscription where SubscriberType.Input == (data: Data?, response: URLResponse) {

        convenience init(subscriber: SubscriberType, session: URLSession, request: URLRequest, data: Data, progress: Progress? = nil) {
            self.init(subscriber: subscriber, progress: progress) { subscription in
                let task = session.uploadTask(with: request, from: data) { [weak subscription] data, response, error in
                    subscription?.complete(response: response, error: error) { (data: data, response: $0) }
                }
                return (task, Int64(data.count))
            }
        }
    }

#endif
