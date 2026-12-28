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

            /// The response body and the response. The status code is not checked.
            public typealias Output = (data: Data?, response: URLResponse)
            /// `URLError(.fileDoesNotExist)` when ``file`` is not a readable file, the transport error, or
            /// `URLError(.badServerResponse)` when there is no response.
            public typealias Failure = any Error

            /// The file to upload.
            public let file: URL
            /// The request to send.
            public let request: URLRequest
            /// The session that runs the task.
            public let session: URLSession
            /// The parent of the task's progress. The task takes one unit per byte of the file, and is not
            /// added when the size cannot be read. The parent's `totalUnitCount` is not changed.
            public let progress: Progress?

            /// Creates a publisher. No task starts until a subscriber requests a value.
            public init(request: URLRequest, file: URL, session: URLSession, progress: Progress? = nil) {
                self.request = request
                self.session = session
                self.file = file
                self.progress = progress
            }

            /// Gives the subscriber a subscription. Each subscriber starts its own upload.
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
                guard RoundTripSupport.isReadableFile(at: file) else {
                    throw URLError(.fileDoesNotExist)
                }
                let task = session.uploadTask(with: request, fromFile: file) { [weak subscription] data, response, error in
                    subscription?.complete(response: response, error: error) { (data: data, response: $0) }
                }
                return (task, RoundTripSupport.fileSize(at: file))
            }
        }
    }

#endif
