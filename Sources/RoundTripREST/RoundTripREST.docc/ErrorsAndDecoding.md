# REST errors and decoding

See which errors a REST client throws, and when it decodes a response.

``RestClient`` checks the status codes passed in `validStatusCode` before decoding. It throws `ApiError.invalidStatusCode` for an unexpected response, `ApiError.emptyResponseBody` when there is no body to decode, and `ApiError.responseDecodingFailed` when JSON decoding fails. Declare the result as `ApiResponse` when the server sends no body or no JSON.

```swift
import Foundation
import RoundTrip
import RoundTripREST

struct User: Decodable {
    let id: Int
    let name: String
}

func showUser(for request: some URLRequestConvertible, using client: RestClient) async throws {
    do {
        let result: ApiOperationResult<User> = try await client.execute(
            request: request,
            validStatusCode: [200]
        )
        print(result.value.name)
    } catch let error as ApiError {
        switch error {
        case let .invalidStatusCode(status, _):
            print("Unexpected status: \(status)")
        case let .responseDecodingFailed(data, underlying):
            print("Could not decode \(data?.count ?? 0) bytes: \(underlying)")
        default:
            throw error
        }
    }
}
```

## Dates

The clients read ISO 8601 dates with or without a fraction of a second, and write whole seconds. To write milliseconds, pass an encoder that uses `.iso8601WithMilliseconds`. An encoder of your own replaces the default one, so set the other strategies you need as well.

```swift
let encoder = JSONEncoder()
encoder.dateEncodingStrategy = .iso8601WithMilliseconds
```

`.iso8601WithMilliseconds` throws `EncodingError.invalidValue` for a date before `Date.distantPast` or after the year 9999.

`Time` reads `HH:mm:ss` and ignores a fraction of a second. `TimelessDate` reads `yyyy-MM-dd`. Both accept another separator, and throw a `DecodingError` with the coding path and the value for text that is not a time or date. `UnixTimestamp` rounds a `Date` to the nearest millisecond, and `Distance` gives `nil` for text that is not a finite number.

If you pass your own `JSONDecoder`, `.iso8601WithOptionalFraction` reads both forms on every platform version.

## Errors that are not an ApiError

An error that your code throws while it builds a request, or in an ``AccessTokenRefresher``, reaches the caller unchanged. Cancelling a request throws `ApiError.cancelled`, also while it waits for a token refresh.

## Observing errors

On Apple platforms, subscribe to the error subject passed to `RestClient` if the app needs to observe REST `ApiError` values centrally. It receives cancellations too, but none of the errors that are not an `ApiError`. Request-specific code should still handle errors where it starts the request.
