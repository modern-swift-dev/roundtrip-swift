---
title: "Getting started"
description: "Add RoundTrip to a package, send a request, decode the response, and handle errors."
group: Start
---

<a id="build-and-send-a-request"></a>

# Getting started

Add the package, send one request, decode its JSON, and handle what can go wrong.

<a id="install-the-package"></a>

## Installation

Add the package to your dependencies:

```swift title="Package.swift"
.package(
    url: "https://github.com/modern-swift-dev/roundtrip-swift.git",
    from: "{{version}}"
)
```

Add `RoundTrip` to the target that sends requests. Add `RoundTripREST` too if it calls a REST API.

```swift title="Package.swift"
.product(name: "RoundTrip", package: "roundtrip-swift"),
.product(name: "RoundTripREST", package: "roundtrip-swift")
```

For a server or a command-line tool on Linux, read [Differences on Linux](/docs/roundtrip-swift/documentation/linux/) before you write code.

## Construct a request

```swift
import Foundation
import RoundTrip

func makeUserRequest(id: Int) -> URLRequestBuilder {
    URLRequestBuilder(string: "https://example.com/users/\(id)")!
        .setMethod(.get)
        .addHeader(.accept(.json))
}
```

`HttpClient` accepts anything that conforms to `URLRequestConvertible`: a `URLRequestBuilder`, a `URLRequest`, a `URL`, or your own type. [Request construction](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/requestconstruction/) covers paths, queries, and bodies.

## Execute and decode

`HttpClient` returns the response for any status code, so check the status before you decode the body.

```swift
struct User: Decodable {
    let id: Int
    let name: String
}

func loadUser(id: Int, using client: HttpClient) async throws -> User {
    let response = try await client.execute(request: makeUserRequest(id: id))
    try response.checkForStatusCodeValidity(validStatusCode: [200])

    guard let data = response.data else {
        throw ApiError.emptyResponseBody
    }
    do {
        return try JSONDecoder().decode(User.self, from: data)
    } catch {
        throw ApiError.responseDecodingFailed(data, error)
    }
}
```

`response.payloadAs(User.self)` is a shorter way to decode. It reads ISO 8601 dates. When decoding fails, it returns `nil` instead of the error.

Create one `HttpClient` and reuse it. It owns a `URLSession`.

## Handle errors

When the network fails, `HttpClient` throws the original `URLError`. Read `asApiError` to handle every failure with one type.

```swift
func showUser(id: Int, using client: HttpClient) async {
    do {
        let user = try await loadUser(id: id, using: client)
        print(user.name)
    } catch {
        switch error.asApiError {
        case .networkUnreachable:
            print("Check your connection.")
        case let .invalidStatusCode(status, _):
            print("The server answered \(status).")
        case let .responseDecodingFailed(_, underlying):
            print("Unexpected response: \(underlying)")
        case .cancelled:
            break
        default:
            print("The request failed: \(error)")
        }
    }
}
```

[Error cases](/docs/roundtrip-swift/documentation/error-cases/) lists all of them.

<a id="use-the-rest-client"></a>

## Next steps

- [Choose between HttpClient and RestClient](/docs/roundtrip-swift/documentation/choosing-a-client/): the second one checks the status and decodes the body for you.
- [Set up a REST client](/docs/roundtrip-swift/api/roundtrip-rest/documentation/roundtriprest/restclientguide/) with a base URL, an API key, and default headers.
- [Test with mocked URL loading](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/testing/), without a server.
- [Run the example package](https://github.com/modern-swift-dev/roundtrip-swift/tree/main/Examples), a complete program with both clients.
