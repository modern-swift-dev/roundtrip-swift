# WebSockets

Exchange messages with a server over a WebSocket.

Open a WebSocket with ``HttpClient/webSocket(request:)``. The method returns once the server accepts the handshake. Send with ``WebSocketConnection/send(_:)``, and iterate the connection to receive each ``WebSocketConnection/Message``.

```swift
import Foundation
import RoundTrip

let client = HttpClient()
let request = URLRequestBuilder(string: "wss://example.com/socket")!
let socket = try await client.webSocket(request: request)

let receiver = Task {
    for try await message in socket {
        if case let .text(text) = message {
            print(text)
        }
    }
}

try await socket.send(.text("hello"))
try await socket.send(.data(Data([1, 2, 3])))
```

Sending and receiving are independent, so one task can send while another iterates. Iterate from one task at a time.

The method throws `ApiError.invalidStatusCode`, with an `ApiResponse` holding the response headers, when the server answers the handshake with a status other than `101`. Headers from the request are sent with the handshake. The handshake is always a `GET` without a body, whatever the request sets.

To offer subprotocols, set the `Sec-WebSocket-Protocol` header of the request, for example to `graphql-transport-ws, graphql-ws`. The method throws `URLError.badServerResponse` when the server picks a subprotocol that you did not offer.

## Closing

Iteration ends when either side closes the connection with a close frame. Every message the server sends before its close frame arrives before iteration ends, even when the server closes right after sending. Iteration throws when the connection fails without a close frame. It also throws when the server breaks the protocol, for example with a masked frame or text that is not valid UTF-8, and the client then closes the connection with `protocolError` (`1002`).

Once iteration ends, ``WebSocketConnection/closeCode`` and ``WebSocketConnection/closeReason`` hold the code and reason of the close frame, so you can tell a normal close from any other. After a local close, they hold the code and reason you passed.

```swift
for try await message in socket {
    print(message)
}
if socket.closeCode != .normalClosure {
    let reason = socket.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    print("Closed with \(String(describing: socket.closeCode?.rawValue)): \(reason)")
}
```

``WebSocketConnection/close(code:reason:)`` sends the close frame with the code and reason you pass, for example `unsupportedData` (`1003`) or `invalidFramePayloadData` (`1007`).

```swift
socket.close(code: .unsupportedData, reason: Data("binary frames are not supported".utf8))
```

The codes `noStatusReceived` (`1005`), `abnormalClosure` (`1006`) and `tlsHandshakeFailure` (`1015`) can't be sent, because the protocol reserves them for reporting how a connection ended. If you pass one of them, the close frame has no code or reason, and ``WebSocketConnection/closeCode`` is `noStatusReceived`.

Cancelling the iterating task, or releasing the connection, closes it with `goingAway`. The client does not reconnect.

``WebSocketConnection/send(_:)`` waits while the server does not read. Cancelling its task also closes the connection with `goingAway`, because the message may be partly sent, and `send` throws `URLError.cancelled`. To limit how long a message may take, cancel the task that sends it.

The close frame the client sends is best effort. `URLSessionWebSocketTask` sometimes ends the connection without sending it, so the server sees the connection drop without a close code, usually reported as `1006`. How often depends on the system: rarely on a developer Mac, often on some CI machines. Servers should not depend on receiving the client's close code. Pass no reason, or a UTF-8 reason of 2 to 123 bytes: `URLSessionWebSocketTask` sends no close frame for a one-byte reason and a malformed one for a reason over 123 bytes.

## Pings and timeouts

The client answers the server's pings with pongs by itself while a task iterates the connection. It never sends pings on its own. Call ``WebSocketConnection/ping(timeout:)`` on your own schedule when the server expects the client to ping. It waits up to 10 seconds for the pong by default, then throws `URLError.timedOut`. Cancelling the calling task ends the wait with `CancellationError`. Neither closes the connection.

Keep a task iterating the connection, even when you only send. On Apple platforms, `URLSessionWebSocketTask` stops reading soon after iteration does, so it leaves later server pings unanswered and ``WebSocketConnection/ping(timeout:)`` times out. On Linux, the client keeps reading until 1 MiB of messages waits for you, then stops until you iterate again. In both cases no message is lost: the server has to wait.

The handshake, including the connection to the server, has to finish within the `timeoutInterval` of the request if you set one, and otherwise within the session's `timeoutIntervalForRequest`. A timeout of 0 means no limit. The timeouts apply to the handshake only. An open connection never times out from inactivity, so it stays open while the server sends nothing or only pings.

## Message size

The client receives messages of up to 1 MiB, the default `maximumMessageSize` of `URLSessionWebSocketTask`. A larger incoming message makes iteration throw `POSIXError(.EMSGSIZE)` ("Message too long"), and the client closes the connection with `messageTooBig` (`1009`). ``WebSocketConnection/closeCode`` stays `nil`, because the server sent no close frame. The limit doesn't apply to messages the client sends.

## Linux

On Linux, ``WebSocketConnection`` runs on SwiftNIO instead of `URLSession`, with the same behavior, limits and errors, with these differences:

- The client always sends its close frame.
- The handshake does not follow redirects. A redirect throws `ApiError.invalidStatusCode` with the response headers, like any other status than `101`.
- The client sets the headers that control the handshake itself, and replaces your values: `Host`, `Connection`, `Upgrade`, `Content-Length`, `Transfer-Encoding`, and the `Sec-WebSocket-` headers other than `Sec-WebSocket-Protocol`.
- Text that is not valid UTF-8 closes the connection with `invalidFramePayloadData` (`1007`) instead of `protocolError`.
- A message can have up to 16,384 fragments. One with more fragments counts as too big.
- A request timeout of 60 seconds, the default of `URLRequest`, counts as not set.
- From the session configuration, the client applies `httpAdditionalHeaders` and `timeoutIntervalForRequest` only. It ignores proxies, cookies and the session delegate, and TLS validates the server against the system's trust store.
- `URLSessionWebSocketTask.CloseCode` is a closed enumeration on Linux, so ``WebSocketConnection/closeCode`` reports a code it does not name, such as `1012` to `1014` or an application code from 4000 to 4999, as `unsupportedData`.

## REST clients

Clients built on RoundTripREST should call `RestClient.webSocket(request:)` instead. It returns the same ``WebSocketConnection``, adds the client's base URL and default headers, runs on the `NetworkService` session with its access-token refresh, and sends errors to the client's error subject. RoundTripREST's "WebSockets with a REST client" article covers it.

## Combine

``HttpClient/webSocketClient(request:keepAlive:)`` and the main-actor ``WSSClient`` it creates are deprecated. Use ``HttpClient/webSocket(request:)`` in new code. ``WebSocketConnection`` has no keep-alive timer, so call ``WebSocketConnection/ping(timeout:)`` from your own task when the server expects pings.

Existing code receives connection and message events through Combine:

<!-- separate example -->

```swift
import Combine
import RoundTrip

let client = HttpClient()
let request = URLRequestBuilder(string: "wss://example.com/socket")!
let socket = try client.webSocketClient(request: request)
let events = socket.event.sink { event in
    switch event {
        case .connected:
            socket.send(text: "hello")
        case let .textMessageReceived(text):
            print(text)
        default:
            break
    }
}

socket.connect()
```

Send after `connected`. A message sent while the client is not connected publishes `messageFailed`. A connection that ends with a close frame publishes `disconnected`, and one that is lost without it publishes `failure`. After `disconnect()`, the client never publishes `connected`.

Keep the Combine cancellable for as long as you need events. Call `disconnect()` when the connection is no longer needed. Configure `WSSClient.KeepAliveConfig` when the server expects pings.
