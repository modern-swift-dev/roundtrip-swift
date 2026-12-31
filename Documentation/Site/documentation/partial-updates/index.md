---
title: "Send a partial update"
description: "Change some fields of a value with PATCH, and tell a field to keep from a field to clear."
group: Guides
order: 5
---

# Send a partial update

A `PATCH` request changes some fields and keeps the others. An optional can't express this, because `nil` could mean "keep this field" or "set it to `null`". `PatchableValue` has a case for each:

| Value | JSON |
| --- | --- |
| `.unmodified` | The key is left out |
| `.modified("Ada")` | `"Ada"` |
| `.deleted` | `null` |

## Send the fields that change

```swift
import Foundation
import RoundTrip
import RoundTripREST

struct UserPatch: Encodable, Sendable {
    var name: PatchableValue<String> = .unmodified
    var nickname: PatchableValue<String> = .unmodified
    var city: PatchableValue<String> = .unmodified
}

struct UpdateUser: URLRequestConvertible {
    let id: Int
    let patch: UserPatch

    func buildRequest(baseUrl: URL?, encoder: JSONEncoder) throws -> URLRequest {
        guard let baseUrl else { throw ApiError.invalidURL }
        var request = URLRequest(url: baseUrl.appending(path: "users/\(id)"))
        request.patch()
        request.contentJson()
        try request.codableBody(patch, encoder: encoder)
        return request
    }
}

func rename(_ id: Int, using client: RestClient) async throws {
    // Sends {"name": "Ada", "nickname": null}
    let patch = UserPatch(name: .modified("Ada"), nickname: .deleted)
    let _: ApiResponse = try await client.execute(
        request: UpdateUser(id: id, patch: patch),
        validStatusCode: [200, 204]
    )
}
```

`PatchableValue.update(value:)` makes a value from an optional: `.modified` for a value, and `.deleted` for `nil`.

## Where a key can be left out

`.unmodified` works for a property of a type with synthesized `Codable`. In a hand-written conformance, pass the property to `encode(_:forKey:)` or `encodeIfPresent(_:forKey:)`.

In an array, a dictionary, or a generic type, the key can't be left out. Encoding `.unmodified` there throws `EncodingError.invalidValue`.

## Decode a patch

If the type is `Codable`, a server in Swift can decode it too. A missing key gives `.unmodified`, and `null` gives `.deleted`. If the property is optional, a missing key gives `nil` instead.
