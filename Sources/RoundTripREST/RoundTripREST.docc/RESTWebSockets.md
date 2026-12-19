# WebSockets

[Documentation index](<doc:RoundTripREST>)

Open a WebSocket with ``RestClient/webSocket(request:)``. This is the recommended path for REST clients. The request gets the client's base URL and default headers, and an `https` base URL works without changing the scheme. The method returns once the server accepts the handshake. Send on the result, and iterate it to receive each `WebSocketConnection.Message`.

```swift
struct UpdatesSocket: URLRequestConvertible {
    func buildRequest(baseUrl: URL?, encoder: JSONEncoder) throws -> URLRequest {
        guard let baseUrl else { throw ApiError.invalidURL }
        return URLRequest(url: baseUrl.appending(path: "updates"))
    }
}

let socket = try await client.webSocket(request: UpdatesSocket())
try await socket.send(.text("subscribe"))
for try await message in socket {
    print(message)
}
```

The handshake runs on the network service. ``NetworkService`` applies its server trust policy, and when the server answers `401` to a handshake with a `Bearer` token, it refreshes the token once through its ``AccessTokenRefresher`` and retries, as it does for `execute`.

A handshake status other than `101` throws `ApiError.invalidStatusCode` with an `ApiResponse` that holds the response headers. Errors go to the client's error subject, as they do for `execute`.

Once open, the connection behaves as RoundTrip's WebSockets article describes: iteration ends when either side sends a close frame, cancelling the iterating task closes the connection, and the client does not reconnect or send keep-alive pings.

## Custom network services

``NetworkServiceProtocol`` provides a default ``NetworkServiceProtocol/webSocket(request:)`` that opens the connection on the conformer's `session` without refreshing access tokens. Implement the method to add your own refresh or retry behavior.

## Combine

``RestClient/webSocketClient(request:keepAlive:)`` still creates a main-actor ``WSSClient`` that publishes events through Combine. The REST client article covers it.
