# Cancellation and concurrency

[Documentation index](<doc:RoundTrip>)

`HttpClient` is `Sendable` and may be shared by concurrent tasks. Treat request values and decoded models according to their own concurrency requirements.

Treat cancellation as a normal outcome when a screen or parent task goes away. Handle `ApiError.cancelled` or `URLError.cancelled` where the calling feature needs to distinguish cancellation from a failed request.

To stop all work owned by an `HttpClient`, call `invalidate()`. Every later request throws `URLError.cancelled`. Pass `recreate: true` to use the client again: it gets a new session with its original configuration. Requests that were in progress are cancelled in both cases. On Linux, event streams and WebSocket connections that are already open stay open; cancel the task that iterates them instead. A publisher made before the call uses the new session, or fails with a cancellation error when there is none.

`WSSClient` and `BackgroundHttpClient` have APIs that interact with Combine and the main actor. Receive UI updates on the main actor, and keep long-running transfer ownership outside short-lived views.
