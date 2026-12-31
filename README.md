# RoundTrip

RoundTrip sends HTTP requests from Swift, on top of `URLSession`. The `RoundTrip` product builds and sends single requests, and reads event streams and WebSockets. The `RoundTripREST` product adds a client for a whole API, with a base URL, default headers, status checks, JSON decoding, and token refresh.

**[Read the documentation](https://modern-swift-dev.github.io/docs/roundtrip-swift/)** for the guides, the differences on Linux, and the API reference.

## Install

Add the package:

```swift title="Package.swift"
dependencies: [
    .package(
        url: "https://github.com/modern-swift-dev/roundtrip-swift.git",
        from: "4.0.0"
    )
]
```

Add one or both products to the target that uses them:

```swift title="Package.swift"
.product(name: "RoundTrip", package: "roundtrip-swift"),
.product(name: "RoundTripREST", package: "roundtrip-swift")
```

RoundTrip supports Swift 6.4 on Linux and iOS 18, macOS 15, tvOS 18, watchOS 11, and visionOS 2 or newer. On Linux, a client has to live as long as the process: see [Differences on Linux](https://modern-swift-dev.github.io/docs/roundtrip-swift/documentation/linux/).

## Use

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
```

For an API with many requests, see [Choose between HttpClient and RestClient](https://modern-swift-dev.github.io/docs/roundtrip-swift/documentation/choosing-a-client/). The [example package](Examples) is a complete program with both clients.

## Contribute

See [CONTRIBUTING.md](CONTRIBUTING.md). RoundTrip is available under the [MIT license](LICENSE).
