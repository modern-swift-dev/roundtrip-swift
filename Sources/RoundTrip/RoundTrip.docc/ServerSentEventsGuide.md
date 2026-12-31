# Server-sent events

Receive events from a server as it sends them.

Open a `text/event-stream` response with ``HttpClient/serverSentEvents(request:)``. Iterate the result to receive each ``ServerSentEvent`` as the server sends it.

```swift
import Foundation
import RoundTrip

func printUpdates(using client: HttpClient) async throws {
    let request = URLRequestBuilder(string: "https://example.com/updates")!
    let events = try await client.serverSentEvents(request: request)

    for try await event in events where event.event == "update" {
        print(event.data)
    }
}
```

The client sends `Accept: text/event-stream`. It throws `ApiError.invalidStatusCode` for a status outside `200..<300` and for `204`, with which a server asks the client to stop reconnecting. It throws `ApiError.responseDecodingFailed` when the response has another content type.

Iteration ends when the server closes the stream. Cancelling the iterating task closes the connection.

## Opening and silence

On Apple platforms the call returns when the first byte of the body arrives, not when the headers do. A server should therefore send a comment line, such as `: ok`, at once. On Linux the call returns with the headers.

By default, a stream that receives no data for 60 seconds fails with `URLError.timedOut`. Set `timeoutInterval` on the `URLRequest` to change that, or let the server send a comment line regularly. The request never uses the local cache, so every stream reaches the server.

## Streams that are cut off

On Apple platforms, a stream that is cut off can look complete. When a server or a proxy closes an HTTP/1.1 connection between two chunks, `URLSession` reports no error, so iteration delivers every event and then ends normally. On Linux, iteration throws.

Let the server send an event that marks the end of the stream, and treat a stream that ends without it as cut off:

```swift
/// Returns whether the stream was complete. If not, resume it with the last ID.
func printEvents(_ events: ServerSentEvents) async throws -> Bool {
    for try await event in events {
        if event.event == "done" {
            return true
        }
        print(event.data)
    }
    return false
}
```

When the connection fails in another way, such as a reset, iteration throws on every platform. `URLSession` can then drop data that arrived right before the failure, so resume with the ID of the last event you received.

## Lifetime

A stream goes on when you release its ``HttpClient``. It ends when you cancel the iterating task or release the stream. The streams of a `RestClient` or `NetworkService` end with their client on Apple platforms, so keep that client for as long as you read.

## Resuming a stream

The client does not reconnect. To resume a stream, open a new one and send the last received ``ServerSentEvent/id`` in a `Last-Event-ID` header. ``ServerSentEvent/retry`` holds the reconnection delay the server last requested, if any.

```swift
func resumeUpdates(after lastEventID: String?, using client: HttpClient) async throws -> ServerSentEvents {
    var request = URLRequestBuilder(string: "https://example.com/updates")!
    if let lastEventID {
        request = request.addHeader("Last-Event-ID", value: lastEventID)
    }
    return try await client.serverSentEvents(request: request)
}
```

Three details matter when you resume:

- ``ServerSentEvent/id`` is `nil` until the stream you are reading sets an ID, even when the request sent one. Keep the ID you had when an event reports `nil`.
- An ID or a retry time that the server sends without data is only visible on the next event that has data.
- On Apple platforms, `URLSession` cuts a header value at its first character outside Latin-1. Use IDs made of ASCII characters.

## Linux

Keep one ``HttpClient`` for the life of the process, and open all streams on it. Foundation aborts the process when it releases a `URLSession` that holds an idle HTTPS connection, and releasing a client releases its sessions. ``HttpClient/invalidate(recreate:)`` with `recreate: true` releases one, too.

The streams of a client run beside its session, so `invalidate()` does not close open streams. Cancel the iterating task, or release the stream, to close it.

Read events as fast as they arrive. When more than 16 MiB wait for you, the connection closes, and iteration throws `URLError.dataLengthExceedsMaximum` after it delivered what had arrived. On Apple platforms the server has to wait instead. Foundation has no way to pause a transfer on Linux.

## REST clients

Clients built on RoundTripREST should call `RestClient.serverSentEvents(request:validStatusCode:)` instead. It returns the same ``ServerSentEvents`` sequence, adds the client's base URL and default headers, runs on the `NetworkService` session with its access-token refresh, and throws `ApiError.invalidStatusCode` with the response body and headers. RoundTripREST's "Server-sent events with a REST client" article covers it, including resumption with `Last-Event-ID`.
