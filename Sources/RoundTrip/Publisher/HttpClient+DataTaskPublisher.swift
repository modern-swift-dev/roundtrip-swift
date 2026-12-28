#if canImport(Combine)
    import Combine
    import Foundation

    extension HttpClient {

        /// Loads a request on the session the client has when the subscriber requests a value.
        ///
        /// Foundation's own publisher ends the process when that session is invalidated.
        struct DataTaskPublisher: Publisher {
            typealias Output = (data: Data, response: URLResponse)
            typealias Failure = any Error

            let request: URLRequest
            let sessionOwner: SessionOwner

            func receive<S: Subscriber & Sendable>(subscriber: S) where DataTaskPublisher.Failure == S.Failure,
                DataTaskPublisher.Output == S.Input {
                let subscription = URLSession.TransferTaskSubscription(subscriber: subscriber, progress: nil) { [request, sessionOwner] subscription in
                    let task = try sessionOwner.withSession { session in
                        session.dataTask(with: request) { [weak subscription] data, response, error in
                            subscription?.complete(response: response, error: error) { (data: data ?? Data(), response: $0) }
                        }
                    }
                    return (task, nil)
                }
                subscriber.receive(subscription: subscription)
            }
        }
    }
#endif
