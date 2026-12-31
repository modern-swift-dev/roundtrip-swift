---
title: "Differences on Linux"
description: "What RoundTrip does not have on Linux, what behaves differently, and how to keep a process safe."
group: Reference
order: 1
---

# Differences on Linux

The async API of both products works on Linux. Some API needs an Apple framework, and Foundation behaves differently in some cases.

## Imports and the REST client

On Linux, `URLRequest` and `URLSession` are in `FoundationNetworking`. Import it where a sample of this site uses them. There is no Combine, so `RestClient` has no `errorSubject` parameter, and API errors are only thrown.

```swift
import Foundation
import FoundationNetworking
import RoundTrip
import RoundTripREST

struct APIBaseURL: BaseURLProvider {
    let baseURL = URL(string: "https://example.com")
}

struct NoAPIKey: ApiKeyProvider {
    var apiKey: String? { get async { nil } }
}

let client = RestClient(
    baseURLProvider: APIBaseURL(),
    apiKeyProvider: NoAPIKey(),
    service: NetworkService(),
    headerProvider: nil
)
```

## Keep clients for the life of the process

Create each `HttpClient`, `RestClient`, and `NetworkService` once, and never release it. The same goes for the `session` of your own `NetworkServiceProtocol` types.

Foundation aborts the process when it releases a `URLSession` that holds an idle HTTPS connection. Any HTTPS call can leave one behind. Releasing a client releases its sessions, and `HttpClient.invalidate(recreate: true)` replaces one. RoundTrip can't prevent this. Any number of requests, event streams, and downloads on one client is safe.

## API that only Apple platforms have

| Missing on Linux | Use instead |
| --- | --- |
| The publishers of `HttpClient`, `URLSession`, and `URLRequestAdapter`, and `ApiError.fail()` | The async methods |
| The `httpHeaders` publisher of `NetworkService` | `ApiResponse.headers` of each response |
| `WSSClient` and `webSocketClient(request:keepAlive:)`, which are deprecated | `webSocket(request:)` |
| `BackgroundHttpClient` | `HttpClient` |
| `ServerTrustPolicy`, and the `serverTrustPolicy` parameter of `NetworkService` | The certificates of the system |
| Multipart parts from a `UIImage` | A part from `Data` or a file |
| `URLRequestBuilder.MimeType.universalType` | `rawValue` |

## Requests and transfers

- **Upload progress** stays at 0 until the upload ends, and then moves to 1. **Download progress** stays at 0. Foundation does not report the bytes.
- **Redirects** with status `307` or `308` lose the body of the request.
- **A download** leaves no file behind unless it succeeds. RoundTrip writes the body itself, because Foundation does not delete the temporary files of its download tasks.
- **MIME types**: `URL.preferedMimeType` knows only common file extensions.

## Sessions and cancellation

The event streams of a client share a second `URLSession`, and its async downloads share a third one. Both use the configuration of the client's session, without its URL cache. Each WebSocket has its own connection.

`cancelAll()` and `invalidate()` cancel requests and downloads. They do not close open event streams and WebSockets, and neither does releasing the client. Cancel the task that iterates, or release the stream or connection.

## Event streams

- **`serverSentEvents`** returns when the headers arrive. On Apple platforms, it returns when the first byte of the body arrives.
- **A slow reader** or **a connection that closes between two chunks** makes the stream fail. On Apple platforms, the server waits for a slow reader, and a stream that was cut off can look complete. [Server-sent events](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/serversenteventsguide/#Linux) has the details.

## WebSockets

`WebSocketConnection` runs on [SwiftNIO](https://github.com/apple/swift-nio) instead of `URLSession`. Foundation uses libcurl for WebSockets, and some distributions build libcurl without them. It does not use the proxies, cookies, or delegate of the session, and does not follow redirects. [WebSockets](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/websockets/#Linux) lists all the differences.

## Errors and logs

- **An HTTPS server with an untrusted certificate** gives `ApiError.networkUnreachable` or `ApiError.unknown`, not `insecureConnection`. A WebSocket gives `insecureConnection`.
- **Logs**: errors go to standard error instead of the unified logging system. Debug messages are not logged.
