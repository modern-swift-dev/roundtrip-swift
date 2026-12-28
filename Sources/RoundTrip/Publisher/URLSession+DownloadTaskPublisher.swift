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

            /// The destination of the file and the response. The status code is not checked.
            public typealias Output = (url: URL, response: URLResponse)
            /// The transport error, the error from moving the file, or `URLError(.badServerResponse)` when
            /// there is no response.
            public typealias Failure = any Error

            /// Where the downloaded file is moved. The download fails when a file is already there.
            public let destination: URL
            /// The request to send.
            public let request: URLRequest
            /// The session that runs the task.
            public var session: URLSession {
                sessionOwner.session
            }

            /// The parent of the task's progress. Its `totalUnitCount` is not changed.
            public let progress: Progress?
            /// The units of ``progress`` that this download takes.
            public let pendingUnitCount: Int64

            private let sessionOwner: SessionOwner
            private let rejectsErrorStatus: Bool

            /// Creates a publisher. No task starts until a subscriber requests a value.
            public init(request: URLRequest, destination: URL, session: URLSession, progress: Progress? = nil, pendingUnitCount: Int64 = 1) {
                self.init(
                    request: request,
                    destination: destination,
                    sessionOwner: SessionOwner(session),
                    rejectsErrorStatus: false,
                    progress: progress,
                    pendingUnitCount: pendingUnitCount
                )
            }

            /// Creates a publisher that uses the session its owner has on the first demand.
            /// - parameter rejectsErrorStatus: Whether an HTTP status outside `200..<300` fails with
            ///   `ApiError.invalidStatusCode`, and its body is not moved to `destination`
            init(
                request: URLRequest,
                destination: URL,
                sessionOwner: SessionOwner,
                rejectsErrorStatus: Bool,
                progress: Progress?,
                pendingUnitCount: Int64
            ) {
                self.request = request
                self.sessionOwner = sessionOwner
                self.rejectsErrorStatus = rejectsErrorStatus
                self.destination = destination
                self.progress = progress
                self.pendingUnitCount = pendingUnitCount
            }

            /// Gives the subscriber a subscription. Each subscriber starts its own download.
            public func receive<S: Subscriber & Sendable>(subscriber: S) where DownloadTaskPublisher.Failure == S.Failure,
                DownloadTaskPublisher.Output == S.Input {
                let subscription = DownloadTaskSubscription(
                    subscriber: subscriber,
                    sessionOwner: sessionOwner,
                    request: request,
                    destination: destination,
                    rejectsErrorStatus: rejectsErrorStatus,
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

        convenience init(
            subscriber: SubscriberType,
            sessionOwner: SessionOwner,
            request: URLRequest,
            destination: URL,
            rejectsErrorStatus: Bool = false,
            progress: Progress? = nil,
            pendingUnitCount: Int64 = 1
        ) {
            self.init(subscriber: subscriber, progress: progress) { subscription in
                let task = try sessionOwner.withSession { session in
                    session.downloadTask(with: request) { temporaryFile, response, error in
                        subscription.complete(response: response, error: error) { response in
                            if rejectsErrorStatus, let response = response as? HTTPURLResponse, !(200 ..< 300).contains(response.statusCode) {
                                throw ApiError.invalidStatusCode(response.statusCode, ApiResponse(file: nil, response: response))
                            }
                            guard let temporaryFile else {
                                throw URLError(.fileDoesNotExist)
                            }
                            try FileManager.default.moveItem(at: temporaryFile, to: destination)
                            return (url: destination, response: response)
                        }
                    }
                }
                return (task, pendingUnitCount)
            }
        }
    }

#endif
