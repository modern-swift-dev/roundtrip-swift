---
title: "RoundTrip"
description: "Send HTTP requests, call REST APIs, and read event streams and WebSockets from Swift."
---

<a id="roundtrip"></a>

`URLSession` moves bytes. The rest is your work: build the URL, encode the body, check the status, decode the JSON, and turn each failure into an error that the app can show. An app repeats this for every request. Expired access tokens, multipart uploads, and event streams need much more code.

RoundTrip does this work on top of `URLSession`. The `RoundTrip` product builds and sends single requests. The `RoundTripREST` product adds a client for a whole API, with a base URL, default headers, status checks, JSON decoding, and token refresh.

```swift
import Foundation
import RoundTrip

struct User: Decodable {
    let id: Int
    let name: String
}

func loadUser(using client: HttpClient) async throws -> User {
    let request = URLRequestBuilder(string: "https://example.com/users/42")!
        .addHeader(.accept(.json))

    let response = try await client.execute(request: request)
    try response.checkForStatusCodeValidity(validStatusCode: [200])
    return try JSONDecoder().decode(User.self, from: response.data ?? Data())
}

let client = HttpClient()
let user = try await loadUser(using: client)
```

## When not to use it

- **You send a few plain requests.** For a `GET` that returns JSON, `URLSession.shared.data(from:)` and a `JSONDecoder` are enough.
- **You need your own session delegate.** `HttpClient` and `NetworkService` create their own session and don't accept a delegate. For a `RestClient`, you can write your own `NetworkServiceProtocol` type. To pin certificates, `NetworkService` has a `serverTrustPolicy` on Apple platforms.
- **You expect automatic retries.** RoundTrip sends a request again only after it refreshed an access token. It does not reconnect event streams or WebSockets. The system can retry the transfers of `BackgroundHttpClient`.
- **Your Linux process creates and releases clients.** On Linux, [a client has to live as long as the process](/docs/roundtrip-swift/documentation/linux/#keep-clients-for-the-life-of-the-process).

## Compared with URLSession

| | `URLSession` | RoundTrip |
| --- | --- | --- |
| Build a request | `URLComponents`, and header names as text | [`URLRequestBuilder`](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/requestconstruction/), with typed methods and headers |
| A status such as 404 | Returned like any response | `RestClient` throws an error with the response. `HttpClient` has a method to check it. |
| JSON | You encode and decode it | `RestClient` decodes the response |
| An expired access token | You write the refresh and the retry | [One refresh](/docs/roundtrip-swift/documentation/refreshing-tokens/) for all requests that wait for it |
| A multipart upload | You write the format of the body | [A builder](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/multipart/) that writes to a file |
| Server-sent events | You parse the lines | [A sequence of events](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/serversenteventsguide/) |
| WebSocket messages | You call `receive()` for each one | [A sequence of messages](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/websockets/) |
| A redirect to another server | Custom headers, such as an API key, go along | `HttpClient` and `RestClient` remove them. [`BackgroundHttpClient` can't](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/asyncrequests/#Redirects). |
| Dependencies | None | Kronos on Apple platforms except watchOS, SwiftNIO on Linux |

## Next steps

- [Get started](/docs/roundtrip-swift/documentation/getting-started/): add the package, send a request, and handle errors.
- [Choose between HttpClient and RestClient](/docs/roundtrip-swift/documentation/choosing-a-client/).
- [Write requests for a REST client](/docs/roundtrip-swift/documentation/rest-requests/): the task you will do most.
- <a id="apple-platforms-and-linux"></a><a id="apple-platforms"></a>[Differences on Linux](/docs/roundtrip-swift/documentation/linux/).
