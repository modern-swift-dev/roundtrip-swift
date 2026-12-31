# Migrating from SLHttp

Replace the SLHttp library of SwiftLibs with RoundTrip.

RoundTrip extracts the HTTP library previously shipped as `SLHttp` in SwiftLibs. Update imports and target dependencies first:

<!-- not compiled: the old package is not a dependency of this one -->
```swift
// Before
import SLHttp

// After
import RoundTrip
```

The primary HTTP types keep their names: `HttpClient`, `URLRequestBuilder`, `URLRequestConvertible`, `MultipartBody`, `ApiResponse`, and `ApiError`.

Add RoundTrip as a package dependency, replace `.product(name: "SLHttp", package: "SwiftLibs")` with `.product(name: "RoundTrip", package: "roundtrip-swift")`, and update tests to import `RoundTrip`. The extracted package supports Linux without its Combine API. [Differences on Linux](https://modern-swift-dev.github.io/docs/roundtrip-swift/documentation/linux/) lists the API that stays Apple-only.

RoundTrip uses Swift 6 concurrency checking. `WSSClient`, its factory methods, `BackgroundHttpClient.init`, and `BackgroundHttpClient.finishedTask` are main-actor isolated. Call them from `@MainActor` code or cross to the main actor with `await MainActor.run`. `ApiError` no longer conforms to SwiftLibs' `CapturableError`; add that conformance in your application if it still uses the SwiftLibs logging protocol.
