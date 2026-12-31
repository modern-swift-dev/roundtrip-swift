---
title: "Refresh an access token"
description: "Replace an expired access token and send the request again, without code in each request."
group: Guides
order: 3
---

# Refresh an access token

Access tokens expire. Give `NetworkService` an `AccessTokenRefresher`, and it replaces the token when the server answers `401` to a request with a `Bearer` token. It then sends the request again.

## Store and refresh the tokens

One actor can hold the tokens, give them to the client, and replace them:

```swift
import Foundation
import RoundTrip
import RoundTripREST

struct Tokens: Decodable, Sendable {
    let accessToken: String
    let refreshToken: String
}

actor TokenStore: ApiKeyProvider, AccessTokenRefresher {
    private var tokens: Tokens

    init(tokens: Tokens) {
        self.tokens = tokens
    }

    var apiKey: String? {
        tokens.accessToken
    }

    func refreshAccessToken(
        after _: String,
        execute: @escaping NetworkRequestExecutor
    ) async throws -> String? {
        var request = URLRequest(url: URL(string: "https://example.com/token")!)
        try request.postJson(body: ["refreshToken": tokens.refreshToken], encoder: JSONEncoder())
        request.timeoutInterval = 10

        let response = try await execute(request)
        guard response.is200, let newTokens = response.payloadAs(Tokens.self) else {
            return nil
        }
        tokens = newTokens
        return newTokens.accessToken
    }
}
```

- **Send the request with `execute`.** It never refreshes. A call to the same service can wait for itself forever.
- **Set a short `timeoutInterval`.** Every request with the expired token waits for the refresh.
- **Return `nil` to give up.** The caller then gets the `401`. If you throw an error, the caller gets that error.

## Connect it to the client

Pass the store to the service. Also pass it as the `apiKeyProvider` when you [set up the REST client](/docs/roundtrip-swift/api/roundtrip-rest/documentation/roundtriprest/restclientguide/), so that new requests use the new token.

```swift
func makeService(store: TokenStore) -> NetworkService {
    NetworkService(accessTokenRefresher: store)
}
```

Requests must have an `Authorization: Bearer …` header. [Add the API key](/docs/roundtrip-swift/documentation/rest-requests/#add-the-api-key) shows how to set it. The refresh then works for requests, uploads, event streams, and WebSocket handshakes, but not for `NetworkService.download`.

## Many requests at once

Requests that fail with the same token share one refresh. [The REST client article](/docs/roundtrip-swift/api/roundtrip-rest/documentation/roundtriprest/restclientguide/#Access-tokens) has the rules for late requests, and for requests that can't be sent twice. [REST cancellation and concurrency](/docs/roundtrip-swift/api/roundtrip-rest/documentation/roundtriprest/cancellationandconcurrency/) explains what happens when you cancel a request that waits.
