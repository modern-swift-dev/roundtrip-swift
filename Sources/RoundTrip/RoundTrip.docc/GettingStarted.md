# Getting started

[Documentation index](<doc:RoundTrip>)

RoundTrip supports iOS 18, macOS 15, tvOS 18, watchOS 11, visionOS 2, and Linux. On Linux, the Combine API, `WSSClient`, `BackgroundHttpClient` and `ServerTrustPolicy` are unavailable, and `WebSocketConnection` runs on SwiftNIO. The README lists the differences.

The watchOS lane runs the remaining compatible suites. Five Mocker-backed test files use `#if !os(watchOS)` because watchOS does not route POST and upload requests through a custom `URLProtocol`. The other Apple platforms run those tests.

Add RoundTrip to a Swift Package Manager manifest:

```swift
.package(
    url: "https://github.com/modern-swift-dev/roundtrip-swift.git",
    from: "1.0.0"
)
```

Add the `RoundTrip` product to the app target. For local development against a checkout, use `.package(path: "../roundtrip-swift")` instead.

Create a request and execute it with `HttpClient`:

```swift
import RoundTrip

let request = URLRequestBuilder(string: "https://example.com/status")!
    .setMethod(.get)
let response = try await HttpClient().execute(request: request)
try response.checkForStatusCodeValidity(validStatusCode: [200])
```

Use a `URLRequest` directly when a builder adds no value. It already conforms to ``URLRequestConvertible``.
