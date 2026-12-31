# Server-sent events with a REST client

Receive server-sent events with the base URL and headers of a REST client.

Open a `text/event-stream` response with ``RestClient/serverSentEvents(request:validStatusCode:)``. This is the recommended path for REST clients. The request gets the client's base URL and default headers, plus `Accept: text/event-stream`. Iterate the result to receive each `ServerSentEvent` as the server sends it.

```swift
import Foundation
import RoundTrip
import RoundTripREST

struct UpdatesRequest: URLRequestConvertible {
    var lastEventID: String?

    func buildRequest(baseUrl: URL?, encoder: JSONEncoder) throws -> URLRequest {
        guard let baseUrl else { throw ApiError.invalidURL }
        var request = URLRequest(url: baseUrl.appending(path: "updates"))
        request.setValue(lastEventID, forHTTPHeaderField: "Last-Event-ID")
        return request
    }
}

func printUpdates(using client: RestClient) async throws {
    let events = try await client.serverSentEvents(request: UpdatesRequest())
    for try await event in events where event.event == "update" {
        print(event.data)
    }
}
```

The request runs on the network service. ``NetworkService`` applies its server trust policy, and when the server answers `401` to a request with a `Bearer` token, it refreshes the token once through its ``AccessTokenRefresher`` and retries, as it does for `execute`.

The default valid status code is `200`. A status outside `validStatusCode` throws `ApiError.invalidStatusCode` with an `ApiResponse` that holds the response body and headers. A success response with another content type throws `ApiError.responseDecodingFailed`. Errors go to the client's error subject, as they do for `execute`.

Iteration ends when the server closes the stream. Cancelling the iterating task closes the connection.

## Opening and silence

On Apple platforms the call returns when the first byte of the body arrives, not when the headers do. A server should therefore send a comment line, such as `: ok`, at once. On Linux the call returns with the headers.

By default, a stream that receives no data for 60 seconds fails with `URLError.timedOut`. Set `timeoutInterval` on the `URLRequest` to change that, or let the server send a comment line regularly. The request never uses the local cache, so every stream reaches the server.

## Streams that are cut off

On Apple platforms, a stream that is cut off can look complete. When a server or a proxy closes an HTTP/1.1 connection between two chunks, `URLSession` reports no error, so iteration delivers every event and then ends normally. On Linux, iteration throws. Let the server send an event that marks the end of the stream, and treat a stream that ends without it as cut off.

When the connection fails in another way, such as a reset, iteration throws on every platform. `URLSession` can then drop data that arrived right before the failure, so resume with the ID of the last event you received.

## Lifetime

On Apple platforms, releasing the ``RestClient`` or its ``NetworkService`` ends the open streams and WebSockets with `URLError.cancelled`. A stream does not keep its client alive, so keep the client for as long as you read. The streams of an `HttpClient` go on without it.

## Resuming a stream

The client does not reconnect, and `ServerSentEvent.retry` is informational. To resume, open a new stream whose request sends the last received `ServerSentEvent.id` in a `Last-Event-ID` header:

```swift
func resumeUpdates(after lastEventID: String?, using client: RestClient) async throws -> ServerSentEvents {
    try await client.serverSentEvents(request: UpdatesRequest(lastEventID: lastEventID))
}
```

Three details matter when you resume:

- `ServerSentEvent.id` is `nil` until the stream you are reading sets an ID, even when the request sent one. Keep the ID you had when an event reports `nil`.
- An ID or a retry time that the server sends without data is only visible on the next event that has data.
- On Apple platforms, `URLSession` cuts a header value at its first character outside Latin-1. Use IDs made of ASCII characters.

## Linux

Keep one ``NetworkService`` for the life of the process, and open all streams on it. Foundation aborts the process when it releases a `URLSession` that holds an idle HTTPS connection, and releasing a service releases its sessions. The same goes for the `session` of your own ``NetworkServiceProtocol`` type.

The streams of a service run beside its session, so ``NetworkService/invalidate()``, ``NetworkService/cancelAll()`` and releasing the service do not close open streams. Cancel the iterating task, or release the stream, to close it.

Read events as fast as they arrive. When more than 16 MiB wait for you, the connection closes, and iteration throws `URLError.dataLengthExceedsMaximum` after it delivered what had arrived. On Apple platforms the server has to wait instead. Foundation has no way to pause a transfer on Linux.

## Custom network services

``NetworkServiceProtocol`` provides a default ``NetworkServiceProtocol/serverSentEvents(request:validStatusCode:)`` that streams on the conformer's `session` without refreshing access tokens. Implement the method to add your own refresh or retry behavior.
