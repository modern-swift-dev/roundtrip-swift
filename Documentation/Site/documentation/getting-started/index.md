---
title: "Getting started with RoundTrip"
description: "Install RoundTrip and send HTTP or REST requests."
---

Getting started

# Build and send a request

This guide installs the package, sends a request, decodes the JSON response, handles errors, and then moves the same request to a REST client.

## Install the package

```swift
dependencies: [
    .package(
        url: "https://github.com/modern-swift-dev/roundtrip-swift.git",
        from: "{{version}}"
    )
]
```

Add `RoundTrip` for direct HTTP operations. Add `RoundTripREST` when requests share a base URL and client configuration.

```swift
.product(name: "RoundTrip", package: "roundtrip-swift"),
.product(name: "RoundTripREST", package: "roundtrip-swift")
```

RoundTrip requires Swift 6.4 (Xcode 27). It supports iOS 18, macOS 15, tvOS 18, watchOS 11, visionOS 2, and Linux. On Linux, keep each client for the life of the process: Foundation can abort the process when a client is released after an HTTPS call.

## Construct a request

```swift
import Foundation
import RoundTrip

let request = URLRequestBuilder(string: "https://example.com/users/42")!
    .setMethod(.get)
    .addHeader(.accept(.json))
```

`HttpClient` accepts anything that conforms to `URLRequestConvertible`: a `URLRequestBuilder`, a `URLRequest`, a `URL`, or your own type.

## Execute and decode

This is the complete request. `HttpClient` returns the response for any status code, so check the status before you decode the body.

```swift
import Foundation
import RoundTrip

struct User: Decodable {
    let id: Int
    let name: String
}

func loadUser(using client: HttpClient) async throws -> User {
    let request = URLRequestBuilder(string: "https://example.com/users/42")!
        .setMethod(.get)
        .addHeader(.accept(.json))

    let response = try await client.execute(request: request)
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

`response.payloadAs(User.self)` is a shorter way to decode. It reads ISO 8601 dates, and it returns `nil` instead of the decoding error when it fails.

Create one `HttpClient` and reuse it. It owns a `URLSession`.

## Handle errors

A transfer failure, such as no network, arrives from `HttpClient` as the original `URLError`. Read `asApiError` to handle every failure with one type.

```swift
func showUser(using client: HttpClient) async {
    do {
        let user = try await loadUser(using: client)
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

## Use the REST client

`RestClient` from `RoundTripREST` adds a base URL, default headers, status validation, and decoding. Describe the base URL, the API key and the shared headers with small types, and describe each request with a `URLRequestConvertible`.

```swift
import Combine
import Foundation
import RoundTrip
import RoundTripREST

struct APIBaseURL: BaseURLProvider {
    let baseURL = URL(string: "https://example.com")
}

struct APIKey: ApiKeyProvider {
    var apiKey: String? {
        get async { "secret" }
    }
}

struct APIHeaders: DefaultHttpHeaderProvider {
    func provideDefaultHeaders() -> [String: String] {
        ["Accept": "application/json"]
    }
}

struct GetUser: URLRequestConvertible {
    let id: Int
    let token: String

    func buildRequest(baseUrl: URL?, encoder _: JSONEncoder) throws -> URLRequest {
        guard let baseUrl else { throw ApiError.invalidURL }
        var request = URLRequest(url: baseUrl.appending(path: "users/\(id)"))
        request.bearerTokenAuthorization(token)
        return request
    }
}

func makeRestClient(errors: PassthroughSubject<ApiError, Never>) -> RestClient {
    RestClient(
        baseURLProvider: APIBaseURL(),
        apiKeyProvider: APIKey(),
        service: NetworkService(),
        headerProvider: APIHeaders(),
        errorSubject: errors
    )
}

func loadUser(using client: RestClient) async throws -> User {
    let request = try await GetUser(id: 42, token: client.requireApiKey())
    let result: ApiOperationResult<User> = try await client.execute(request: request)
    return result.value
}
```

The client does not add the API key to requests. Read it with `apiKey()` or `requireApiKey()` and set it on the request, as `GetUser` does.

`execute` accepts status `200` unless you pass `validStatusCode`. It throws `ApiError`: `invalidStatusCode` for another status, `emptyResponseBody` when there is no body, `responseDecodingFailed` when the body does not match your type, and the mapped transfer error. It also sends each `ApiError` to the error subject, so you can log errors in one place. On Linux, import `FoundationNetworking` instead of `Combine`, and leave out the `errorSubject` argument.

## Next steps

- [Examples](/docs/roundtrip-swift/examples/) of uploads, downloads, streams, pagination and token refresh.
- [RoundTrip API reference](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/).
- [RoundTripREST API reference](/docs/roundtrip-swift/api/roundtrip-rest/documentation/roundtriprest/).
