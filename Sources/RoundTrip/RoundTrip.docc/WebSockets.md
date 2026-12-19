# WebSockets

[Documentation index](<doc:RoundTrip>)

Open a WebSocket with ``HttpClient/webSocket(request:)``. The method returns once the server accepts the handshake. Send with ``WebSocketConnection/send(_:)``, and iterate the connection to receive each ``WebSocketConnection/Message``.

```swift
let request = URLRequestBuilder(string: "wss://example.com/socket")!
let socket = try await HttpClient().webSocket(request: request)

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

The method throws `ApiError.invalidStatusCode`, with an `ApiResponse` holding the response headers, when the server answers the handshake with a status other than `101`. Headers from the request are sent with the handshake.

Iteration ends when either side closes the connection with a close frame. Read ``WebSocketConnection/closeCode`` and ``WebSocketConnection/closeReason`` to learn why. Iteration throws when the connection fails without one.

```swift
socket.close(code: .normalClosure)
```

Cancelling the iterating task, or releasing the connection, closes it with `goingAway`. The client does not reconnect or send keep-alive pings. Call ``WebSocketConnection/ping()`` on your own schedule when the server expects them.

## REST clients

Clients built on RoundTripREST should call `RestClient.webSocket(request:)` instead. It returns the same ``WebSocketConnection``, adds the client's base URL and default headers, runs on the `NetworkService` session with its access-token refresh, and sends errors to the client's error subject. RoundTripREST's WebSockets article covers it.

## Combine

``HttpClient/webSocketClient(request:keepAlive:)`` creates a main-actor ``WSSClient`` that publishes connection and message events through Combine.

```swift
import Combine

let request = URLRequestBuilder(string: "wss://example.com/socket")!
let socket = try HttpClient().webSocketClient(request: request)
let events = socket.event.sink { event in
    if case let .textMessageReceived(text) = event {
        print(text)
    }
}

socket.connect()
socket.send(text: "hello")
```

Keep the Combine cancellable for as long as you need events. Call `disconnect()` when the connection is no longer needed. Configure `WSSClient.KeepAliveConfig` when the server expects pings.
