# Request construction

[Documentation index](<doc:RoundTrip>)

``URLRequestBuilder`` starts with HTTPS and an `Accept: */*` header. Set the host and path, then add method, headers, query parameters, or a body.

```swift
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

`build()` returns an optional because URL components may not form a valid URL. Treat a nil result as request encoding failure before starting a transfer.

For reusable request definitions, conform a value type to ``URLRequestConvertible``. Its `buildRequest(baseUrl:encoder:)` method lets a REST client supply the base URL and JSON encoder.
