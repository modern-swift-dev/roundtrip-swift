# Migrating from SLREST

Replace the SLREST library of SwiftLibs with RoundTripREST.

RoundTripREST extracts the REST library previously shipped as `SLREST` in SwiftLibs. It depends on the separate `RoundTrip` HTTP product.

<!-- not compiled: the old package is not a dependency of this one -->
```swift
// Before
import SLHttp
import SLREST

// After
import RoundTrip
import RoundTripREST
```

Add the `roundtrip-swift` package dependency, then replace the SwiftLibs products with `.product(name: "RoundTrip", package: "roundtrip-swift")` and `.product(name: "RoundTripREST", package: "roundtrip-swift")`. The main REST names stay the same: `RestClient`, `NetworkService`, `BaseURLProvider`, `ApiKeyProvider`, and `DefaultHttpHeaderProvider`.

RoundTripREST supports Linux without its Combine API. [Differences on Linux](https://modern-swift-dev.github.io/docs/roundtrip-swift/documentation/linux/) lists the API that stays Apple-only.

The REST provider, service, and client protocols now conform to `Sendable`, so implementations must satisfy Swift 6 concurrency checking. WebSocket factories are main-actor isolated. `NetworkService` and its session delegate are final, and the delegate's header subject is immutable; replace subclasses with protocol-based wrappers or injected implementations of `NetworkServiceProtocol`.
