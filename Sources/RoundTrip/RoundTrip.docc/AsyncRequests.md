# Async requests

[Documentation index](<doc:RoundTrip>)

`HttpClient.execute(request:)` returns an ``ApiResponse`` with response data, status code, MIME type, and HTTP headers.

```swift
import Foundation
import RoundTrip

struct Profile: Decodable {
    let name: String
}

let client = HttpClient()

func loadProfile() async throws -> Profile {
    let request = URLRequestBuilder(string: "https://example.com/profile")!
    let response = try await client.execute(request: request)
    try response.checkForStatusCodeValidity(validStatusCode: [200])

    guard let profile = response.payloadAs(Profile.self) else {
        throw ApiError.responseDecodingFailed(response.data, ApiError.emptyResponseBody)
    }
    return profile
}
```

Call `execute` from an `async` function. At the top level of `main.swift`, Swift can choose the Combine method of the same name.

For an in-memory upload, call `upload(request:data:progress:)`. For a file, call `fileUpload(request:from:progress:)`. A file that is missing or unreadable throws `ApiError.fileNotFound`, and nothing is sent. Both return `ApiResponse`; validate the status and decode the body just as you would for a data request.

## Redirects

``HttpClient`` follows redirects. One that leaves the origin of the request (its scheme, host and port) keeps only the headers that describe the content, such as `Accept`, `Accept-Language`, `Content-Type` and `User-Agent`. It drops every other header, such as an API key, `Authorization` or `Cookie`, and a later redirect back to the first origin does not restore them. A redirect within the origin keeps all headers.

Two cases are up to `URLSession`:

- It adds the `httpAdditionalHeaders` of the session configuration to every request, whatever its origin. Set credentials on the request instead.
- A background session follows redirects without asking the client, so `BackgroundHttpClient` cannot drop headers.

On Linux, Foundation loses the body of a request redirected with `307` or `308`.
