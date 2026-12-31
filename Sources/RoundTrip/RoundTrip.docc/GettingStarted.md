# Getting started

Add RoundTrip to a package and send a first request.

RoundTrip requires Swift 6.4 (Xcode 27). It supports iOS 18, macOS 15, tvOS 18, watchOS 11, visionOS 2, and Linux. On Linux, the Combine API, `WSSClient`, `BackgroundHttpClient` and `ServerTrustPolicy` are unavailable, and `WebSocketConnection` runs on SwiftNIO. Keep clients for the life of the process there, because Foundation can abort the process when one is released after an HTTPS call. The README lists the differences.

Add RoundTrip to a Swift Package Manager manifest:

```swift
.package(
    url: "https://github.com/modern-swift-dev/roundtrip-swift.git",
    from: "3.0.0"
)
```

Add the `RoundTrip` product to the app target. For local development against a checkout, use `.package(path: "../roundtrip-swift")` instead.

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
