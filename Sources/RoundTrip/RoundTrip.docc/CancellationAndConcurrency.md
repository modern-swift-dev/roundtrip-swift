# Cancellation and concurrency

Share a client between tasks, and stop requests that are no longer needed.

`HttpClient` is `Sendable` and may be shared by concurrent tasks. Treat request values and decoded models according to their own concurrency requirements.

Treat cancellation as a normal outcome when a screen or parent task goes away. Handle `ApiError.cancelled` or `URLError.cancelled` where the calling feature needs to distinguish cancellation from a failed request.

To stop all work owned by an `HttpClient`, call `invalidate()`. Every later request throws `URLError.cancelled`. Pass `recreate: true` to use the client again: it gets a new session with its original configuration. Requests that were in progress are cancelled in both cases. On Linux, event streams and WebSocket connections that are already open stay open; cancel the task that iterates them instead. A publisher made before the call uses the new session, or fails with a cancellation error when there is none.

The data, upload and download publishers follow the rules of `URLSession.DataTaskPublisher`. Cancelling a subscription does not wait for a value that its subscriber is receiving on another thread, so a subscriber can call `DispatchQueue.main.sync` while the main thread cancels. An event that was already on its way can therefore still arrive right after `cancel()` returns, and no other follows it. A custom subscriber does not have to store its subscription: a started transfer keeps it until it ends or is cancelled.

`WSSClient` and `BackgroundHttpClient` have APIs that interact with Combine and the main actor. Receive UI updates on the main actor, and keep long-running transfer ownership outside short-lived views.
