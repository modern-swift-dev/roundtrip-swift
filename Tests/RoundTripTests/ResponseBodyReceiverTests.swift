#if canImport(FoundationNetworking)
    import Foundation
    import FoundationNetworking
    @testable import RoundTrip
    import Testing

    @Suite(.timeLimit(.minutes(1))) struct ResponseBodyReceiverTests {

        @Test func `a task that ends before its response is awaited still reports its error`() async {
            let receiver = ResponseBodyReceiver()
            receiver.finish(URLError(.cancelled))

            let error = await #expect(throws: URLError.self) {
                try await receiver.response()
            }
            #expect(error?.code == .cancelled)
        }
    }
#endif
