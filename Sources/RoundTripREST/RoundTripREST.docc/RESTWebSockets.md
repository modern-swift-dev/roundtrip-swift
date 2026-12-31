# WebSockets with a REST client

Open a WebSocket with the base URL and headers of a REST client.

Open a WebSocket with ``RestClient/webSocket(request:)``. This is the recommended path for REST clients. The request gets the client's base URL and default headers, and an `https` base URL works without changing the scheme. The method returns once the server accepts the handshake. Send on the result, and iterate it to receive each `WebSocketConnection.Message`.

```swift
import Foundation
import RoundTrip
import RoundTripREST

struct UpdatesSocket: URLRequestConvertible {
    func buildRequest(baseUrl: URL?, encoder: JSONEncoder) throws -> URLRequest {
        guard let baseUrl else { throw ApiError.invalidURL }
        return URLRequest(url: baseUrl.appending(path: "updates"))
    }
}

func printUpdates(using client: RestClient) async throws {
    let socket = try await client.webSocket(request: UpdatesSocket())
    try await socket.send(.text("subscribe"))
    for try await message in socket {
        print(message)
    }
}
```

The handshake runs on the network service. ``NetworkService`` applies its server trust policy, and when the server answers `401` to a handshake with a `Bearer` token, it refreshes the token once through its ``AccessTokenRefresher`` and retries, as it does for `execute`.

A handshake status other than `101` throws `ApiError.invalidStatusCode` with an `ApiResponse` that holds the response headers. Errors go to the client's error subject, as they do for `execute`.

Once open, the connection behaves as RoundTrip's WebSockets article describes:

- Every message the server sends before its close frame arrives, then iteration ends.
- After iteration ends, `closeCode` and `closeReason` hold the close frame's code and reason.
- `close(code:reason:)` sends the code and reason you pass, best effort: `URLSessionWebSocketTask` sometimes ends the connection without the close frame, so servers should not depend on it. Pass no reason, or one of 2 to 123 bytes. The reserved codes `1005`, `1006` and `1015` can't be sent: the close frame then has no code.
- Cancelling the iterating task closes the connection with `goingAway`. So does cancelling a task that waits in `send`, which then throws `URLError.cancelled`.
- The client answers server pings by itself while a task iterates the connection, and never pings on its own. Keep a task iterating, even when you only send.
- The `timeoutInterval` of the request, or the session's `timeoutIntervalForRequest` when the request sets none, applies to the handshake only, so an open connection never times out from inactivity.
- Incoming messages over 1 MiB make iteration throw `POSIXError(.EMSGSIZE)` and close the connection with `messageTooBig`.
- The client does not reconnect.

## Lifetime

On Apple platforms, releasing the ``RestClient`` or its ``NetworkService`` ends the open WebSockets and event streams with `URLError.cancelled`. A connection does not keep its client alive, so keep the client for as long as you use the connection. On Linux the connection goes on, but keep the client there, too: Foundation can abort the process when a client is released after an HTTPS call.

## Custom network services

``NetworkServiceProtocol`` provides a default ``NetworkServiceProtocol/webSocket(request:)`` that opens the connection on the conformer's `session` without refreshing access tokens. Implement the method to add your own refresh or retry behavior.

## Combine

``RestClient/webSocketClient(request:keepAlive:)`` and the main-actor ``WSSClient`` it creates are deprecated. Unlike ``RestClient/webSocket(request:)``, this factory ignores the client's base URL, default headers and access-token refresh. Use ``RestClient/webSocket(request:)`` in new code. `WebSocketConnection` has no keep-alive timer, so call its `ping(timeout:)` from your own task when the server expects pings. The REST client article covers the deprecated client.
