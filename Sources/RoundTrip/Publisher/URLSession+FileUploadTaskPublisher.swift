#if canImport(Combine)
    import Combine
    import Foundation

    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif

    public extension URLSession {

        /// Create a upload task publisher
        /// - parameter url: The URL for the upload
        /// - parameter file: The File to upload
        /// - parameter progress: The parent progress object to append the child to
        /// - returns: The Publisher
        func fileUploadTaskPublisher(for url: any URLRequestConvertible, file: URL, progress: Progress? = nil) throws -> URLSession.FileUploadTaskPublisher {
            let request = try url.buildRequest(baseUrl: nil, encoder: RoundTripSupport.makeJSONEncoder())

            return .init(request: request, file: file, session: self, progress: progress)
        }

        /// The Upload Task Publisher
        struct FileUploadTaskPublisher: Publisher {

            public typealias Output = (data: Data?, response: URLResponse)
            public typealias Failure = any Error

            public let file: URL
            public let request: URLRequest
            public let session: URLSession
            public let progress: Progress?

            public init(request: URLRequest, file: URL, session: URLSession, progress: Progress? = nil) {
                self.request = request
                self.session = session
                self.file = file
                self.progress = progress
            }

            public func receive<S: Subscriber & Sendable>(subscriber: S) where FileUploadTaskPublisher.Failure == S.Failure,
                FileUploadTaskPublisher.Output == S.Input {
                let subscription = FileUploadTaskSubscription(
                    subscriber: subscriber,
                    session: session,
                    request: request,
                    file: file,
                    progress: progress
                )
                subscriber.receive(subscription: subscription)
            }
        }

        /// The Upload Task Subscription
        typealias FileUploadTaskSubscription<SubscriberType: Subscriber & Sendable> = TransferTaskSubscription<SubscriberType> where
            SubscriberType.Input == (data: Data?, response: URLResponse),
            SubscriberType.Failure == any Error
    }

    extension URLSession.TransferTaskSubscription where SubscriberType.Input == (data: Data?, response: URLResponse) {

        convenience init(subscriber: SubscriberType, session: URLSession, request: URLRequest, file: URL, progress: Progress? = nil) {
            self.init(subscriber: subscriber, progress: progress) { subscription in
                let task = session.uploadTask(with: request, fromFile: file) { [weak subscription] data, response, error in
                    subscription?.complete(response: response, error: error) { (data: data, response: $0) }
                }
                return (task, RoundTripSupport.fileSize(at: file))
            }
        }
    }

#endif
