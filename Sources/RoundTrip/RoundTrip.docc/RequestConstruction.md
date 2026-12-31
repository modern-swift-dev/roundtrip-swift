# Request construction

Build a request from a host, path, headers, query parameters, and body.

A new ``URLRequestBuilder`` uses HTTPS and has an `Accept: */*` header. Set the host and path, then add method, headers, query parameters, or a body.

```swift
import Foundation
import RoundTrip

struct CreateUser: Encodable {
    let name: String
}

guard let request = try URLRequestBuilder()
    .setHost("example.com")
    .setPath("users")
    .setMethod(.post)
    .addHeader(.authorization("Bearer token"))
    .setBody(CreateUser(name: "Ada"))
    .build() else {
    throw ApiError.requestEncodingFailed
}
```

``URLRequestBuilder/setPath(_:)`` replaces the path, ``URLRequestBuilder/appendPath(_:)`` adds to it, and `init?(baseURL:path:)` appends to the path of a base URL. One `/` joins the parts, whichever of them has one, and escapes that the base URL already has, such as `%2F`, stay as they are. A path argument is plain text that the builder percent-encodes. It can't contain a query: `?` is sent as `%3F`, so add query parameters with `addQueryParam(name:value:)` or `addQueryParams(_:)`.

A `Date` in a query or form is sent in ISO 8601 form in GMT, such as `2025-01-31T14:30:00Z`.

The builder sends a body with `POST`, `PUT`, `PATCH` and `DELETE`. With `GET`, the default, or another method, `build()` leaves out the body, and `Content-Length` and `Content-Type` with it. A file-backed multipart body keeps its headers, because the client uploads the file.

`setBody(_:)` takes `Data` as it is and encodes any other `Encodable` value as JSON. For JSON, it sets `Content-Type` and `Content-Length`. A `Data?` does not compile: unwrap it first. `setBody(formEncoded: [])` sends an empty form.

```swift
let login = URLRequestBuilder(string: "https://example.com/login")!
    .setMethod(.post)
    .setBody(formEncoded: [
        .init(name: "user", value: "ada"),
        .init(name: "remember", value: true)
    ])
```

For a partial update, give the properties of the body the type ``PatchableValue``. [Send a partial update](https://modern-swift-dev.github.io/docs/roundtrip-swift/documentation/partial-updates/) shows how.

Header names are case-insensitive: setting `accept` replaces the default `Accept: */*`. `.acceptLanguage(Locale)` sends the BCP 47 identifier without its Unicode extension, such as `zh-Hans-HK`.

`URL.preferedMimeType` gives the MIME type for the extension of a file, and `URLRequestBuilder.MimeType.mimeType(forExtension:)` gives one of the cases of the enum. Both give `application/octet-stream` for a type that they do not know. Linux knows fewer types than Apple platforms, which ask Uniform Type Identifiers, so set the type yourself for a less common file.

`build()` returns an optional because URL components may not form a valid URL. Treat a nil result as request encoding failure before starting a transfer.

For reusable request definitions, conform a value type to ``URLRequestConvertible``. Its `buildRequest(baseUrl:encoder:)` method lets a REST client supply the base URL and JSON encoder.
