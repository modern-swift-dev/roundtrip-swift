---
title: "RoundTrip examples"
description: "RoundTrip examples for requests, uploads, downloads, streams and the REST client."
---

Examples

# Examples

The `Examples` package uses the local checkout, so its source is checked against the current API. The first two snippets below come from it. The other snippets are not compiled with the package.

## Run without network access

```sh
swift run --package-path Examples BasicUsage
swift test --package-path Examples
```

The executable constructs a GET request for `https://example.com?source=basic-usage` and prepares the same request with `RestClient`. It sends nothing unless you pass `--execute`.

## Build a request

```swift
let request = builder
    .setMethod(.get)
    .addHeader(.accept(.json))
    .addQueryParam(name: "source", value: "basic-usage")
    .build()
```

## Configure a REST client

```swift
let restClient = RestClient(
    baseURLProvider: ExampleBaseURLProvider(),
    apiKeyProvider: ExampleAPIKeyProvider(),
    service: NetworkService(),
    headerProvider: nil,
    errorSubject: PassthroughSubject<ApiError, Never>()
)
```

On Linux, leave out the `errorSubject` argument.

[Open the complete example source](https://github.com/modern-swift-dev/roundtrip-swift/tree/main/Examples).

The tasks below are separate snippets for the body of an `async` function. They assume `import Foundation`, `import RoundTrip`, and for the REST snippets `import RoundTripREST`. `client` is an `HttpClient` and `rest` is a `RestClient`, set up as in [Getting started](/docs/roundtrip-swift/documentation/getting-started/).

## Send a JSON body

`setBody` encodes the value and sets `Content-Type` and `Content-Length`. `build()` returns `nil` when the parts do not form a URL.

```swift
struct NewUser: Encodable {
    let name: String
}

guard let request = try URLRequestBuilder(string: "https://example.com/users")?
    .setMethod(.post)
    .setBody(NewUser(name: "Ada"))
    .build() else {
    throw ApiError.requestEncodingFailed
}

let response = try await client.execute(request: request)
try response.checkForStatusCodeValidity(validStatusCode: [201])
```

## Upload a multipart form

`MultipartBody.Builder` writes the body to a temporary file, so a large upload does not have to fit in memory. `multiPartUpload` deletes that file when it finishes.

```swift
let fileURL = URL(filePath: "/path/to/receipt.pdf")

guard let builder = try MultipartBody.Builder() else {
    throw ApiError.fileSystemError
}
builder
    .addJsonPart("metadata", data: ["title": "Receipt"])
    .addBinaryPart("file", fileName: "receipt.pdf", mimeType: "application/pdf", file: fileURL)
let body = try builder.build()

let request = URLRequestBuilder(string: "https://example.com/uploads")!
    .setMethod(.post)
let response = try await client.multiPartUpload(request: request, body: body)
try response.checkForStatusCodeValidity(validStatusCode: [201])
```

`build()` throws when a part could not be added, for example when its file is missing. See [Multipart uploads](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/multipart/).

## Download a file with progress

`download(request:to:progress:)` throws for a status outside `200..<300`, and when a file is already at the destination.

```swift
let destination = URL.temporaryDirectory.appending(path: "report-\(UUID().uuidString).pdf")
let progress = Progress(totalUnitCount: 1)

let response = try await client.download(
    request: URL(string: "https://example.com/report.pdf")!,
    to: destination,
    progress: progress
)
print(response.file?.path ?? "")
```

On Apple platforms, use `BackgroundHttpClient` for transfers that continue while the app is in the background. See [Downloads](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/downloads/).

## Stream server-sent events

The method returns when the response starts to arrive. The loop ends when the server closes the stream. The client does not reconnect.

```swift
let events = try await client.serverSentEvents(request: URL(string: "https://example.com/updates")!)
for try await event in events {
    print(event.event, event.data)
}
```

With a `RestClient`, call `rest.serverSentEvents(request:)` to get the base URL, the default headers and token refresh. See [REST server-sent events](/docs/roundtrip-swift/api/roundtrip-rest/documentation/roundtriprest/restserversentevents/).

## Open a WebSocket

Send on the connection, and iterate it to receive. The loop ends when the connection closes with a close frame.

```swift
let socket = try await client.webSocket(request: URL(string: "wss://example.com/chat")!)
try await socket.send(.text("hello"))

for try await message in socket {
    switch message {
    case let .text(text):
        print(text)
        socket.close()
    case let .data(data):
        print("\(data.count) bytes")
    }
}
```

See [WebSockets](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/websockets/) for close codes, pings and limits.

## Read paginated results

`PagedResults` decodes `count`, `next` and `results`. `hasNext` is `true` when there is a `next` URL and the page is not empty. A `URL` is itself a request, so you can pass `next` back to the client.

```swift
struct Item: Codable, Sendable {
    let id: Int
}

struct FirstPage: URLRequestConvertible {
    func buildRequest(baseUrl: URL?, encoder _: JSONEncoder) throws -> URLRequest {
        guard let baseUrl else { throw ApiError.invalidURL }
        return URLRequest(url: baseUrl.appending(path: "items"))
    }
}

var page: ApiOperationResult<PagedResults<Item>> = try await rest.execute(request: FirstPage())
var items = page.value.results
while page.value.hasNext, let next = page.value.next {
    page = try await rest.execute(request: next)
    items += page.value.results
}
```

The `next` request gets the default headers, but not headers that `FirstPage` set itself.

## Send a partial update

`PatchableValue` separates "leave this field alone" from "set it to `null`". An `.unmodified` property is left out of the JSON.

This works for a property of a keyed container: with synthesized `Codable`, or passed to `encode(_:forKey:)` or `encodeIfPresent(_:forKey:)` in a hand-written conformance. An optional property leaves out the key for `nil` too, and decodes `null` as `.deleted` and a missing key as `nil`. In an array, a dictionary or a generic type, the key cannot be left out, so encoding `.unmodified` there throws `EncodingError.invalidValue`.

```swift
struct UserPatch: Encodable, Sendable {
    var name: PatchableValue<String> = .unmodified
    var nickname: PatchableValue<String> = .unmodified
}

struct UpdateUser: URLRequestConvertible {
    let id: Int
    let patch: UserPatch

    func buildRequest(baseUrl: URL?, encoder: JSONEncoder) throws -> URLRequest {
        guard let baseUrl else { throw ApiError.invalidURL }
        var request = URLRequest(url: baseUrl.appending(path: "users/\(id)"))
        request.patch()
        request.contentJson()
        try request.codableBody(patch, encoder: encoder)
        return request
    }
}

// Sends {"name": "Ada", "nickname": null}
let patch = UserPatch(name: .modified("Ada"), nickname: .deleted)
let response: ApiResponse = try await rest.execute(
    request: UpdateUser(id: 42, patch: patch),
    validStatusCode: [200, 204]
)
```

## Refresh an access token

Give `NetworkService` an `AccessTokenRefresher`. When the server answers `401` to a request that has a `Bearer` token, the service asks for a new token and sends the request once more.

```swift
struct Token: Decodable {
    let accessToken: String
}

final class TokenRefresher: AccessTokenRefresher {
    func refreshAccessToken(
        after failedAccessToken: String,
        execute: @escaping NetworkRequestExecutor
    ) async throws -> String? {
        var request = URLRequest(url: URL(string: "https://example.com/token")!)
        request.post()
        request.timeoutInterval = 10

        let response = try await execute(request)
        try response.checkForStatusCodeValidity(validStatusCode: [200])
        // Store the new token here, so that later requests use it.
        return response.payloadAs(Token.self)?.accessToken
    }
}

let service = NetworkService(accessTokenRefresher: TokenRefresher())
```

Send the refresh request with `execute`, which does not refresh again. Calling the same service directly deadlocks when that request gets a `401` too. Give the refresh a time limit of its own, because every request with the failed token waits for it.

Requests that fail with the same token share one refresh, including those whose `401` arrives after the refresh ended. When the new token is rejected later, the service refreshes that one. Return `nil` to give up; the caller then gets the `401`.

A request with an `httpBodyStream` can't be sent twice, so the caller gets its `401` at once.

## Test without a network

Pass a `URLSessionConfiguration` that has your own `URLProtocol` subclass in `protocolClasses`:

```swift
func makeStubbedClients(stub: URLProtocol.Type) -> (HttpClient, NetworkService) {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [stub]
    return (HttpClient(configuration: configuration), NetworkService(configuration: configuration))
}
```

See [Testing](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/testing/) for a complete stub.
