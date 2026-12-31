---
title: "Write requests for a REST client"
description: "Describe requests with a query, a JSON body, or an API key, and read the response."
group: Guides
order: 1
---

# Write requests for a REST client

Describe each request of an API with a small type that conforms to `URLRequestConvertible`. `RestClient` passes it the base URL and the JSON encoder. The samples take a client that is [already set up](/docs/roundtrip-swift/api/roundtrip-rest/documentation/roundtriprest/restclientguide/), and use this type:

```swift
import Foundation
import RoundTrip
import RoundTripREST

struct Item: Codable, Sendable {
    let id: Int
    let name: String
}
```

## Send a query

```swift
struct SearchItems: URLRequestConvertible {
    let text: String
    let limit: Int

    func buildRequest(baseUrl: URL?, encoder _: JSONEncoder) throws -> URLRequest {
        guard let baseUrl else { throw ApiError.invalidURL }
        return try URLRequest(baseUrl: baseUrl, path: "items", queryParams: ["q": text, "limit": limit])
    }
}

func searchItems(_ text: String, using client: RestClient) async throws -> [Item] {
    let result: ApiOperationResult<[Item]> = try await client.execute(request: SearchItems(text: text, limit: 20))
    return result.value
}
```

Write the path and the query as plain text. RoundTrip percent-encodes them.

## Send JSON

`postJson` sets the method, the body, and the `Accept` and `Content-Type` headers. `putJson` does the same for `PUT`. The client accepts only status `200` by default, so pass the one that the server sends.

```swift
struct CreateItem: URLRequestConvertible {
    let name: String

    func buildRequest(baseUrl: URL?, encoder: JSONEncoder) throws -> URLRequest {
        guard let baseUrl else { throw ApiError.invalidURL }
        var request = URLRequest(url: baseUrl.appending(path: "items"))
        try request.postJson(body: ["name": name], encoder: encoder)
        return request
    }
}

func createItem(_ name: String, using client: RestClient) async throws -> Item {
    let result: ApiOperationResult<Item> = try await client.execute(
        request: CreateItem(name: name),
        validStatusCode: [201]
    )
    return result.value
}
```

## Read a response without JSON

Ask for an `ApiResponse` when the server sends no body, or one that is not JSON.

```swift
struct DeleteItem: URLRequestConvertible {
    let id: Int

    func buildRequest(baseUrl: URL?, encoder _: JSONEncoder) throws -> URLRequest {
        guard let baseUrl else { throw ApiError.invalidURL }
        var request = URLRequest(url: baseUrl.appending(path: "items/\(id)"))
        request.delete()
        return request
    }
}

func deleteItem(_ id: Int, using client: RestClient) async throws {
    let _: ApiResponse = try await client.execute(request: DeleteItem(id: id), validStatusCode: [204])
}
```

## Add the API key

The client does not add the API key to requests. Read it from the client, and pass it to the request. `requireApiKey()` throws `ApiError.authenticationRequired` when the provider has no key.

```swift
struct GetFavorites: URLRequestConvertible {
    let token: String

    func buildRequest(baseUrl: URL?, encoder _: JSONEncoder) throws -> URLRequest {
        guard let baseUrl else { throw ApiError.invalidURL }
        var request = URLRequest(url: baseUrl.appending(path: "favorites"))
        request.bearerTokenAuthorization(token)
        return request
    }
}

func loadFavorites(using client: RestClient) async throws -> [Item] {
    let request = try await GetFavorites(token: client.requireApiKey())
    let result: ApiOperationResult<[Item]> = try await client.execute(request: request)
    return result.value
}
```

## Send a URL

A `URL` and a `URLRequest` are requests too. They ignore the base URL, but still get the default headers. A URL of another server, with another scheme, host, or port than the base URL, gets only the ones that describe the content, such as `Accept`. The client keeps the others, such as an API key, for your own server. If the other server needs them, set them on a `URLRequest`.

## See also

- [REST errors and decoding](/docs/roundtrip-swift/api/roundtrip-rest/documentation/roundtriprest/errorsanddecoding/): dates, and what the client throws.
- [Send a partial update](/docs/roundtrip-swift/documentation/partial-updates/): `PATCH` with only the fields that change.
- [Refresh an access token](/docs/roundtrip-swift/documentation/refreshing-tokens/).
