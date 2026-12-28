# Server-sent events

[Documentation index](<doc:RoundTrip>)

Open a `text/event-stream` response with ``HttpClient/serverSentEvents(request:)``. The method returns once the response headers arrive. Iterate the result to receive each ``ServerSentEvent`` as the server sends it.

```swift
let client = HttpClient()
let request = URLRequestBuilder(string: "https://example.com/updates")!
let events = try await client.serverSentEvents(request: request)

for try await event in events where event.event == "update" {
    print(event.data)
}
```

The client sends `Accept: text/event-stream`. It throws `ApiError.invalidStatusCode` for a status outside `200..<300`, and `ApiError.responseDecodingFailed` when the response has another content type.

Iteration ends when the server closes the stream. Cancelling the iterating task closes the connection.

The client does not reconnect. To resume a stream, open a new one and send the last received ``ServerSentEvent/id`` in a `Last-Event-ID` header. ``ServerSentEvent/retry`` holds the reconnection delay the server last requested, if any.

```swift
let resume = URLRequestBuilder(string: "https://example.com/updates")!
if let id = lastEvent.id {
    resume.addHeader("Last-Event-ID", value: id)
}
let resumed = try await client.serverSentEvents(request: resume)
```

## Linux

Keep one ``HttpClient`` for the life of the process, and open all streams on it. Foundation aborts the process when it releases a `URLSession` that holds an idle HTTPS connection, and releasing a client releases its sessions. ``HttpClient/invalidate(recreate:)`` with `recreate: true` releases one, too.

The streams of a client run beside its session, so `invalidate()` does not close open streams. Cancel the iterating task, or release the stream, to close it.

Read events as fast as they arrive. When more than 16 MiB wait for you, the connection closes, and iteration throws `URLError.dataLengthExceedsMaximum` after it delivered what had arrived. On Apple platforms the server has to wait instead. Foundation has no way to pause a transfer on Linux.

## REST clients

Clients built on RoundTripREST should call `RestClient.serverSentEvents(request:validStatusCode:)` instead. It returns the same ``ServerSentEvents`` sequence, adds the client's base URL and default headers, runs on the `NetworkService` session with its access-token refresh, and throws `ApiError.invalidStatusCode` with the response body and headers. RoundTripREST's Server-sent events article covers it, including resumption with `Last-Event-ID`.
