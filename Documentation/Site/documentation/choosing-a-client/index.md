---
title: "Choose between HttpClient and RestClient"
description: "Compare the two clients of RoundTrip, and see the same request with each of them."
group: Learn
order: 1
---

# Choose between HttpClient and RestClient

Use `RestClient` when your app calls an API: many requests that share a base URL, headers, and an access token. Use `HttpClient` for single requests, and for downloads to a file. An app can use both.

## The same request with each client

`HttpClient` sends a complete request and returns the response. You check the status and decode the body.

```swift
import Foundation
import RoundTrip
import RoundTripREST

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
```

With `RestClient`, a type describes the request. The client gives it the base URL, adds the default headers, checks the status, and decodes the body.

```swift
struct GetUser: URLRequestConvertible {
    let id: Int

    func buildRequest(baseUrl: URL?, encoder _: JSONEncoder) throws -> URLRequest {
        guard let baseUrl else { throw ApiError.invalidURL }
        return URLRequest(url: baseUrl.appending(path: "users/\(id)"))
    }
}

func loadUser(using client: RestClient) async throws -> User {
    let result: ApiOperationResult<User> = try await client.execute(request: GetUser(id: 42))
    return result.value
}
```

## What each client does

| | `HttpClient` | `RestClient` |
| --- | --- | --- |
| Product | `RoundTrip` | `RoundTripREST` |
| URL | Each request has a complete one | Each request receives the base URL |
| Default headers | None | From your `DefaultHttpHeaderProvider` |
| Unexpected status | Returned, except for downloads, event streams, and WebSockets | Thrown, unless it is in `validStatusCode` |
| JSON response | You decode it | Decoded to the type that you ask for |
| Network errors | The original error, such as `URLError` | An `ApiError` |
| All errors in one place | No | The error subject, on Apple platforms |
| Expired access token | You get the `401` | [Refreshed](/docs/roundtrip-swift/documentation/refreshing-tokens/), and the request is sent again |
| Uploads | [Data, files, and multipart forms](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/multipart/) | [Files and multipart forms](/docs/roundtrip-swift/documentation/rest-uploads/) |
| Downloads to a file | [Yes](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/downloads/) | No |
| Event streams and WebSockets | [Yes](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/serversenteventsguide/) | [Yes](/docs/roundtrip-swift/api/roundtrip-rest/documentation/roundtriprest/restserversentevents/), with the base URL, headers, and token refresh |
| Combine publishers | Yes, on Apple platforms | No |

`NetworkService`, which `RestClient` runs on, can download a file with `download(url:in:progress:)`. That method uses none of the client's base URL, headers, or token refresh.

For transfers that go on while an Apple app is in the background, use [`BackgroundHttpClient`](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/downloads/) instead of both.

## Next steps

- [Set up a REST client](/docs/roundtrip-swift/api/roundtrip-rest/documentation/roundtriprest/restclientguide/).
- [Write requests for a REST client](/docs/roundtrip-swift/documentation/rest-requests/).
- [Send async requests with HttpClient](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/asyncrequests/).
