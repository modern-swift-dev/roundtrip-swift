# REST client

Configure a client with a base URL, an API key, and shared headers.

Define small provider types for the base URL, API key, and shared headers. Define request values with `URLRequestConvertible`. A request receives the configured base URL and JSON encoder when the client creates it.

```swift
import Combine
import Foundation
import RoundTrip
import RoundTripREST

struct APIBaseURL: BaseURLProvider {
    let baseURL = URL(string: "https://example.com")
}

struct APIKey: ApiKeyProvider {
    var apiKey: String? { get async { "token" } }
}

struct Headers: DefaultHttpHeaderProvider {
    func provideDefaultHeaders() -> [String: String] {
        ["Accept": "application/json"]
    }
}

struct UserRequest: URLRequestConvertible {
    let id: Int

    func buildRequest(baseUrl: URL?, encoder: JSONEncoder) throws -> URLRequest {
        guard let baseUrl else { throw ApiError.invalidURL }
        return URLRequest(url: baseUrl.appending(path: "users/\(id)"))
    }
}

let client = RestClient(
    baseURLProvider: APIBaseURL(),
    apiKeyProvider: APIKey(),
    service: NetworkService(),
    headerProvider: Headers(),
    errorSubject: PassthroughSubject<ApiError, Never>()
)
```

On Linux, import `FoundationNetworking` instead of `Combine`, and leave out the `errorSubject` argument.

The client does not add the API key to requests. Read it with `apiKey()` or `requireApiKey()` and set it on the request, for example with `bearerTokenAuthorization(_:)`. [Write requests for a REST client](https://modern-swift-dev.github.io/docs/roundtrip-swift/documentation/rest-requests/) shows this, and requests with a query or a JSON body.

Call `execute(request:validStatusCode:)` for an `ApiResponse` or give Swift a `Decodable` result type to receive an `ApiOperationResult`. The default valid status code is 200.

Declare the result as `ApiResponse` when the server sends no body, as with `204`, or a body that is not JSON. An empty body can't be decoded and throws `ApiError.emptyResponseBody`.

Default headers apply only where a request does not set its own value, so a request can override them. `Accept: */*`, which `URLRequestBuilder` adds to every request, counts as not set.

A request can hold the full URL of another server. When its origin (scheme, host and port) differs from that of the base URL, the client adds only the default headers that describe the content, such as `Accept`, `Accept-Language` and `User-Agent`. The others can hold a secret, so set them on the request if that server needs them. For a WebSocket, `ws` counts as `http`, and `wss` as `https`.

## Redirects

A redirect that leaves the origin of the request (its scheme, host and port) drops the headers that can identify the app or its user: the default headers, API keys, `Authorization`, `Cookie` and any other header that does not describe the content. This applies to requests, uploads, event streams and WebSocket handshakes that run on `NetworkService`. A redirect within the origin keeps all headers.

If an API redirects to another server that needs a credential, call that server directly. The same goes for a base URL that redirects from `http` to `https`: use the `https` address. RoundTrip's Async requests article lists what `URLSession` decides itself.

## Access tokens

[Refresh an access token](https://modern-swift-dev.github.io/docs/roundtrip-swift/documentation/refreshing-tokens/) shows a complete refresher.

Give ``NetworkService`` an ``AccessTokenRefresher`` to replace a `Bearer` token that the server rejects with `401`. The service sends the request again with the new token. Requests with the same failed token share one refresh, and the service remembers its result for requests whose `401` arrives later. When the new token is rejected later, the service refreshes that one.

- Send the refresh request with the `execute` closure you receive. A refresher that calls the same service directly deadlocks when that request gets a `401` for the same token.
- Give the refresher its own time limit, such as a short `timeoutInterval` on its request. The service sets none, and every request with the failed token waits.
- A request with an `httpBodyStream` can't be sent again, because its stream was already read. The caller gets the `401` at once. Use `httpBody`, or upload from a file.

## Localized data

``LocalizedData`` is an object whose `values` holds the values by language code, such as `{"values": {"en": "Hello", "fr": "Bonjour"}}`. Codes that differ only in case, such as `en` and `EN`, name the same value.

## WebSocket events

Use ``RestClient/webSocket(request:)`` in new code. <doc:RESTWebSockets> covers it.

The Combine client is deprecated. On the main actor, create a socket with `webSocketClient(request:keepAlive:)` and keep its subscriptions alive. This factory ignores the client's base URL, default headers and access-token refresh, so the request must hold the full `ws` or `wss` URL and every header. The socket exposes its current `state`, the `$state` publisher, and the `event` publisher for incoming messages and connection events.

```swift
let socket = try client.webSocketClient(
    request: URL(string: "wss://example.com/updates")!,
    keepAlive: nil
)
let events = socket.event.sink { event in
    switch event {
        case .connected:
            socket.send(text: "hello")
        case let .textMessageReceived(text):
            print(text)
        default:
            break
    }
}
let states = socket.$state.sink { state in
    print(state.isConnected)
}
socket.connect()
```

Send after `connected`. A message sent while the client is not connected publishes `messageFailed`.

## Uploads

[Upload files with a REST client](https://modern-swift-dev.github.io/docs/roundtrip-swift/documentation/rest-uploads/) has samples.

`upload(request:fileUrl:progress:validStatusCode:)` and `postMultipart(request:progress:validStatusCode:)` return a decoded `ApiOperationResult`, or an `ApiResponse` when the response has no body or is not JSON.

`postMultipart` keeps the method and `Accept` header of the request, so it also sends `PUT` and `PATCH` uploads. A request that sets neither is sent as `POST` and accepts `application/json`. `upload` keeps the method too, and sends a `GET` request as `POST`.

An upload times out after one hour without activity by default. Set `timeoutInterval` on the request to change that. The value 60 is the default of every request, so it counts as not set.

A parent `Progress` grows by the size of the body, and its fraction reaches 1 once the response arrives. An upload that is sent again after a token refresh counts once. RoundTrip's Async requests article covers upload progress.

## Multipart cleanup

`postMultipart` removes the temporary body file after completion, including when request construction fails. `NetworkService` retains the same file through an access-token refresh and retry, then removes it on success or failure. It does not load a second copy of the upload into memory for retry.
