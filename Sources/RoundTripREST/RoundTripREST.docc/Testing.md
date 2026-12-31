# Testing REST clients

Test a REST client with local responses or a test double.

Construct ``NetworkService`` with a `URLSessionConfiguration` whose `protocolClasses` contains a test `URLProtocol` subclass. Pass that service to ``RestClient``. See the [RoundTrip URL loading stub](https://modern-swift-dev.github.io/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/testing/) for a complete example.

For tests that only need to inspect request creation or return predetermined responses, implement ``NetworkServiceProtocol`` with a small test double. Keep it local to the test target and have it record the `URLRequest` passed to `execute`:

```swift
import Combine
import Foundation
import RoundTrip
import RoundTripREST
import Synchronization

final class NetworkServiceStub: NetworkServiceProtocol {
    let session = URLSession(configuration: .ephemeral)
    private let response: ApiResponse
    private let received = Mutex<[URLRequest]>([])

    init(response: ApiResponse) {
        self.response = response
    }

    var requests: [URLRequest] {
        received.withLock { $0 }
    }

    var httpHeaders: AnyPublisher<[AnyHashable: Any], Never> {
        Empty().eraseToAnyPublisher()
    }

    func execute(request: URLRequest) async throws -> ApiResponse {
        received.withLock { $0.append(request) }
        return response
    }

    func upload(request: URLRequest, fileUrl _: URL, timeout _: TimeInterval, progress _: Progress?) async throws -> ApiResponse {
        try await execute(request: request)
    }

    func multiPartUpload(request: URLRequest, body _: MultipartBody, timeout _: TimeInterval, progress _: Progress?) async throws -> ApiResponse {
        try await execute(request: request)
    }

    func download(url _: URL, in _: URL, progress _: Progress?) async throws -> URL {
        throw ApiError.cancelled
    }

    func cancelAll() {}
    func invalidate() {}
}

let service = NetworkServiceStub(response: ApiResponse(status: 200, data: Data(#"{"name":"Ada"}"#.utf8)))
```

On Linux, leave out `Combine` and `httpHeaders`. The default ``NetworkServiceProtocol/serverSentEvents(request:validStatusCode:)`` and ``NetworkServiceProtocol/webSocket(request:)`` use the `session` of the test double, which reaches the network. Implement them too when the tested code calls them.

Use a fixed `BaseURLProvider`, API key provider, and header provider in the same test. This makes it straightforward to assert that `RestClient.createRequest(_:)` applies the configured base URL and headers.
