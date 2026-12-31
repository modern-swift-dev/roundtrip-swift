# Errors and decoding

Check the status of a response, decode its body, and handle failures with one error type.

RoundTrip reports its library errors as ``ApiError``. URLSession failures may still arrive as their original error in async operations, so map them with `error.asApiError` when your application wants one error type. [Error cases](https://modern-swift-dev.github.io/docs/roundtrip-swift/documentation/error-cases/) lists what each error becomes.

Check response status before decoding. ``ApiResponse/payloadAs(_:)`` returns nil when there is no body or decoding fails. Use a throwing `JSONDecoder` when the underlying decoding error matters.

```swift
import Foundation
import RoundTrip

struct User: Decodable {
    let id: Int
    let name: String
}

func printUser(for request: URLRequest, using client: HttpClient) async throws {
    do {
        let response = try await client.execute(request: request)
        try response.checkForStatusCodeValidity(validStatusCode: [200])
        let user = try JSONDecoder().decode(User.self, from: response.data ?? Data())
        print(user)
    } catch let error as ApiError {
        switch error {
        case let .invalidStatusCode(code, _):
            print("Server returned \(code)")
        case .cancelled:
            break
        default:
            throw error
        }
    }
}
```

## Response headers

``ApiResponse/header(_:)`` reads a header whatever the case of its name. ``ApiResponse/headers`` keeps the spelling that `URLSession` gives, which differs from the server's for some names, such as `Etag` for `ETag`, and HTTP/2 servers send lowercase names. `lastModified` and `expires` on `URLResponse` accept the three date formats of RFC 9110.

```swift
func entityTag(of response: ApiResponse) -> String? {
    response.header("ETag")
}
```

The description of an ``ApiResponse``, and of an ``ApiError`` that holds one, gives the status, MIME type and byte count. It leaves out the headers and the body, so that logging an error does not record a cookie. Read ``ApiResponse/headers`` and ``ApiResponse/data`` when you need them.
