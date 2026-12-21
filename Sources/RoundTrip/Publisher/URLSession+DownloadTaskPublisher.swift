#if canImport(Combine)
    import Combine
    import Foundation

    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif

    public extension URLSession {

        /// Create a download task publisher
        /// - parameter url: The URLRequest for the download
        /// - parameter destination: The final placement of the file
        /// - parameter progress: The parent progress object to append the child to
        /// - parameter pendingUnitCount: The value of the download progress
        /// - returns: The Publisher
        /// - throws: An error if the request cannot be built.
        func downloadTaskPublisher(for url: any URLRequestConvertible, destination: URL, progress: Progress? = nil, pendingUnitCount: Int64 = 1) throws -> URLSession.DownloadTaskPublisher {
            let request = try url.buildRequest(baseUrl: nil, encoder: RoundTripSupport.makeJSONEncoder())

            return .init(request: request, destination: destination, session: self, progress: progress, pendingUnitCount: pendingUnitCount)
        }

        /// The Download Task Publisher
        struct DownloadTaskPublisher: Publisher {

            public typealias Output = (url: URL, response: URLResponse)
            public typealias Failure = any Error

            public let destination: URL
            public let request: URLRequest
            public let session: URLSession
            public let progress: Progress?
            public let pendingUnitCount: Int64

            public init(request: URLRequest, destination: URL, session: URLSession, progress: Progress? = nil, pendingUnitCount: Int64 = 1) {
                self.request = request
                self.session = session
                self.destination = destination
                self.progress = progress
                self.pendingUnitCount = pendingUnitCount
            }

            public func receive<S: Subscriber & Sendable>(subscriber: S) where DownloadTaskPublisher.Failure == S.Failure,
                DownloadTaskPublisher.Output == S.Input {
                let subscription = DownloadTaskSubscription(
                    subscriber: subscriber,
                    session: session,
                    request: request,
                    destination: destination,
                    progress: progress,
                    pendingUnitCount: pendingUnitCount
                )
                subscriber.receive(subscription: subscription)
            }
        }

        /// The Download Task Subscription
        typealias DownloadTaskSubscription<SubscriberType: Subscriber & Sendable> = TransferTaskSubscription<SubscriberType> where
            SubscriberType.Input == (url: URL, response: URLResponse),
            SubscriberType.Failure == any Error
    }

    extension URLSession.TransferTaskSubscription where SubscriberType.Input == (url: URL, response: URLResponse) {

        convenience init(subscriber: SubscriberType, session: URLSession, request: URLRequest, destination: URL, progress: Progress? = nil, pendingUnitCount: Int64 = 1) {
            self.init(subscriber: subscriber, progress: progress) { subscription in
                let task = session.downloadTask(with: request) { [weak subscription] temporaryFile, response, error in
                    subscription?.complete(response: response, error: error) { response in
                        guard let temporaryFile else {
                            throw URLError(.fileDoesNotExist)
                        }
                        try FileManager.default.moveItem(at: temporaryFile, to: destination)
                        return (url: destination, response: response)
                    }
                }
                return (task, pendingUnitCount)
            }
        }
    }

#endif
