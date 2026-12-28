# RoundTrip

RoundTrip provides HTTP request construction and async URLSession operations for Apple platforms and Linux. RoundTripREST adds a client for APIs with a shared base URL, default headers, response validation, and JSON decoding.

## Platform support

RoundTrip supports iOS 18, macOS 15, tvOS 18, watchOS 11, visionOS 2, and Linux with Swift 6.4. CI tests Linux in the `swift:6.4` Docker image.

On Linux, the async API is available: `HttpClient`, `RestClient`, `NetworkService`, `RestClientProtocol`, `NetworkServiceProtocol`, `ApiError`, `ApiOperationResult`, `ServerSentEvents` and `WebSocketConnection`. This API stays Apple-only:

- Combine API: the publishers of `HttpClient`, `URLSession` and `URLRequestAdapter`, `ApiError.fail()`, `NetworkServiceProtocol.httpHeaders` and `NetworkServiceDelegate.httpHeaders`. On Linux, `RestClient.init` has no `errorSubject` parameter, so API errors are only thrown.
- The deprecated `WSSClient` in both modules, `HttpClient.webSocketClient(request:keepAlive:)` and `RestClientProtocol.webSocketClient(request:keepAlive:)`.
- `BackgroundHttpClient`.
- `ServerTrustPolicy`, and the `serverTrustPolicy` parameter of `NetworkService.init`.
- `MultipartBody.Part` initializers that take a `UIImage`, and `URLRequestBuilder.MimeType.universalType`.

Linux differs in these ways:

- RoundTrip logs errors to standard error instead of `os.Logger`, and logs no debug messages.
- Keep every `HttpClient`, `RestClient` and `NetworkService`, and the `session` of your own `NetworkServiceProtocol` types, for the life of the process. FoundationNetworking aborts the process when it releases a `URLSession` that holds an idle HTTPS connection, which any HTTPS call can leave behind. Releasing a client releases its sessions, and `invalidate(recreate: true)` replaces one. RoundTrip can't prevent this. Any number of requests, event streams and downloads on one client is safe.
- Upload progress stays at 0 until the upload ends, and then moves to 1. FoundationNetworking does not report the bytes it sends.
- Download progress stays at 0, for the same reason.
- The server-sent event streams of a client share a second `URLSession`, and its async downloads a third one. Both are made from the configuration of the client's session, without its URL cache. Each WebSocket connection runs on its own connection. `cancelAll()` and `invalidate()` cancel the downloads, but do not close streams and WebSocket connections, and neither does releasing the client. Cancel the iterating task, or release the stream or connection, to close it.
- A download leaves no file behind unless it succeeds. RoundTrip writes the body itself, because FoundationNetworking does not delete the temporary files of its download tasks.
- An event stream that is read too slowly fails. When more than 16 MiB wait for the reader, iteration delivers what arrived, then throws `URLError.dataLengthExceedsMaximum`. On Apple platforms the server has to wait instead.
- An event stream whose HTTP/1.1 connection closes between two chunks throws. On Apple platforms it ends like a complete stream, because `URLSession` reports no error.
- `WebSocketConnection` runs on [SwiftNIO](https://github.com/apple/swift-nio) rather than `URLSession`, because FoundationNetworking hands WebSockets to libcurl, which some distributions build without WebSocket support. From the session configuration it applies `httpAdditionalHeaders` and `timeoutIntervalForRequest`, which limits the handshake, but not proxies, cookies or the session delegate. The handshake does not follow redirects. TLS validates the server against the system's trust store.
- An HTTPS server whose certificate is not trusted is reported as `ApiError.networkUnreachable` or `ApiError.unknown`, not `insecureConnection`. `WebSocketConnection` does report `insecureConnection`.
- `URLSessionWebSocketTask.CloseCode` cannot represent a close code it does not name, such as an application code from 4000 to 4999, so `WebSocketConnection.closeCode` reports such a code as `unsupportedData`.

## Install

Add RoundTrip to a Swift Package Manager manifest:

```swift
dependencies: [
    .package(
        url: "https://github.com/modern-swift-dev/roundtrip-swift.git",
        from: "3.0.0"
    )
]
```

Add one or both products to the target that uses them:

```swift
.product(name: "RoundTrip", package: "roundtrip-swift"),
.product(name: "RoundTripREST", package: "roundtrip-swift")
```

For local development against a checkout, use a path dependency instead:

```swift
.package(path: "../roundtrip-swift")
```

## Async request

```swift
import Foundation
import RoundTrip

struct User: Decodable {
    let id: Int
    let name: String
}

let client = HttpClient()

func loadUser() async throws -> User {
    let request = URLRequestBuilder(string: "https://example.com/users/42")!
        .setMethod(.get)

    let response = try await client.execute(request: request)
    try response.checkForStatusCodeValidity(validStatusCode: [200])

    guard let user = response.payloadAs(User.self) else {
        throw ApiError.responseDecodingFailed(response.data, ApiError.emptyResponseBody)
    }
    return user
}
```

## REST request

```swift
import Combine
import Foundation
import RoundTrip
import RoundTripREST

struct APIBaseURL: BaseURLProvider {
    let baseURL = URL(string: "https://example.com")
}

struct NoAPIKey: ApiKeyProvider {
    var apiKey: String? { get async { nil } }
}

struct UserRequest: URLRequestConvertible {
    let id: Int

    func buildRequest(baseUrl: URL?, encoder: JSONEncoder) throws -> URLRequest {
        guard let baseUrl else { throw ApiError.invalidURL }
        return URLRequest(url: baseUrl.appending(path: "users/\(id)"))
    }
}

struct User: Decodable {
    let id: Int
    let name: String
}

let rest = RestClient(
    baseURLProvider: APIBaseURL(),
    apiKeyProvider: NoAPIKey(),
    service: NetworkService(),
    headerProvider: nil,
    errorSubject: PassthroughSubject<ApiError, Never>()
)

func loadUser() async throws -> User {
    let result: ApiOperationResult<User> = try await rest.execute(request: UserRequest(id: 42))
    return result.value
}
```

On Linux, import `FoundationNetworking` instead of `Combine`, and leave out the `errorSubject` argument.

## Documentation

The [central documentation repository](https://github.com/modern-swift-dev/docs) owns Astro, the shared theme, and website/API generation. It builds from `main` daily and on manual runs. Edit page Markdown in `Documentation/Site/` and keep DocC catalogs beside the module sources. See the [docs README](https://github.com/modern-swift-dev/docs/blob/main/README.md) for local build and preview commands. Do not commit generated HTML to this repository.

Read the [RoundTrip documentation](https://modern-swift-dev.github.io/docs/roundtrip-swift/) on GitHub Pages. Start with the [installation and request guide](https://modern-swift-dev.github.io/docs/roundtrip-swift/documentation/getting-started/), then use the generated DocC references for [RoundTrip](https://modern-swift-dev.github.io/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/) and [RoundTripREST](https://modern-swift-dev.github.io/docs/roundtrip-swift/api/roundtrip-rest/).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). RoundTrip is available under the MIT license. See [LICENSE](LICENSE).
