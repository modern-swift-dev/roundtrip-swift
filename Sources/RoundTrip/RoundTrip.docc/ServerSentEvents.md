# Server-sent events

[Documentation index](<doc:RoundTrip>)

Open a `text/event-stream` response with ``HttpClient/serverSentEvents(request:)``. The method returns once the response headers arrive. Iterate the result to receive each ``ServerSentEvent`` as the server sends it.

```swift
let request = URLRequestBuilder(string: "https://example.com/updates")!
let events = try await HttpClient().serverSentEvents(request: request)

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
let resumed = try await HttpClient().serverSentEvents(request: resume)
```
