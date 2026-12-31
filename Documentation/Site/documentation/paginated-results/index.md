---
title: "Read paginated results"
description: "Load the pages of a list one after the other with PagedResults."
group: Guides
order: 2
---

# Read paginated results

Use `PagedResults` when an API returns a list in pages, and each page has the URL of the next one:

```json
{"count": 120, "next": "https://example.com/items?page=2", "results": [{"id": 1}, {"id": 2}]}
```

`results` is required. `count` and `next` can be missing or `null`. For another format, write your own `Decodable` type.

## Load every page

```swift
import Foundation
import RoundTrip
import RoundTripREST

struct Item: Codable, Sendable {
    let id: Int
}

struct FirstPage: URLRequestConvertible {
    func buildRequest(baseUrl: URL?, encoder _: JSONEncoder) throws -> URLRequest {
        guard let baseUrl else { throw ApiError.invalidURL }
        return URLRequest(url: baseUrl.appending(path: "items"))
    }
}

func loadAllItems(using client: RestClient) async throws -> [Item] {
    var page: ApiOperationResult<PagedResults<Item>> = try await client.execute(request: FirstPage())
    var items = page.value.results
    while page.value.hasNext, let next = page.value.next {
        page = try await client.execute(request: next)
        items += page.value.results
    }
    return items
}
```

`hasNext` is `true` when there is a `next` URL and the page is not empty. The loop therefore also ends at an empty page that still has a `next` URL.

## Headers of the next pages

`next` is a complete URL, and a `URL` is itself a request. It gets the default headers of the client, but not the headers that `FirstPage` sets itself. If `next` points to another server than the base URL, it gets [only some of the default headers](/docs/roundtrip-swift/documentation/rest-requests/#send-a-url). If a request needs a token, build a `URLRequest` from `next` and add it:

```swift
func loadPage(_ next: URL, token: String, using client: RestClient) async throws -> PagedResults<Item> {
    var request = URLRequest(url: next)
    request.bearerTokenAuthorization(token)
    let page: ApiOperationResult<PagedResults<Item>> = try await client.execute(request: request)
    return page.value
}
```
