# ``RoundTrip``

Build requests and perform HTTP transfers on Apple platforms and Linux.

## Overview

Use ``URLRequestBuilder`` to construct a request, then pass it to ``HttpClient``. `HttpClient` has async data, upload, multipart, file-upload, and download operations. Server-sent events stream through `serverSentEvents(request:)`, and `webSocket(request:)` opens a WebSocket for two-way messaging. Combine publishers and a Combine WebSocket client are also available on the supported Apple platforms.

## Topics

### Essentials

- <doc:GettingStarted>
- <doc:AsyncRequests>
- <doc:RequestConstruction>

### Transfers

- <doc:Adapters>
- <doc:Multipart>
- <doc:Downloads>
- <doc:WebSockets>
- <doc:ServerSentEventsGuide>

### Errors and execution

- <doc:ErrorsAndDecoding>
- <doc:CancellationAndConcurrency>

### Development

- <doc:Testing>
- <doc:MigrationFromSwiftLibs>
