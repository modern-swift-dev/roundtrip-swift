# Getting started

Add RoundTrip to a package and send a first request.

Add the package `https://github.com/modern-swift-dev/roundtrip-swift.git` to your app or to your `Package.swift`, and add the `RoundTrip` product to the target that sends requests. The [website](https://modern-swift-dev.github.io/docs/roundtrip-swift/documentation/getting-started/) shows the manifest with the current version. For local development against a checkout, use `.package(path: "../roundtrip-swift")`.

On Linux, a part of the API is not available, and a client has to live as long as the process. Read [Differences on Linux](https://modern-swift-dev.github.io/docs/roundtrip-swift/documentation/linux/) first.

Create a request and execute it with `HttpClient` from an `async` function:

```swift
import RoundTrip

let client = HttpClient()

func checkStatus() async throws {
    let request = URLRequestBuilder(string: "https://example.com/status")!
        .setMethod(.get)
    let response = try await client.execute(request: request)
    try response.checkForStatusCodeValidity(validStatusCode: [200])
}
```

Use a `URLRequest` directly when a builder adds no value. It already conforms to ``URLRequestConvertible``.
