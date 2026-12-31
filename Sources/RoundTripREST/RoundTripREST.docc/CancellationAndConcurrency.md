# REST cancellation and concurrency

Cancel the requests of a service, and choose which features share one.

Use `RestClient` from async tasks and propagate cancellation from the caller. A cancelled URLSession operation may surface as `ApiError.cancelled` or `URLError.cancelled` depending on the operation path.

`NetworkService.cancelAll()` cancels every request of that service with `ApiError.cancelled`. A request that is waiting for a new access token is included, and is not sent again. Requests that start afterwards run normally. `invalidate()` also invalidates the session, so every later request throws `ApiError.cancelled`. Create a new service to continue.

Give separate features separate services when their cancellation lifetimes differ. The services can share one ``AccessTokenRefresher``: requests that fail with the same token at the same time then share a refresh, and `cancelAll()` on one service leaves the requests of the others running. A shared refresh continues while a request of any service waits for it. It runs on the session of the service that started it, so `invalidate()` on that service still ends it for the others.

The error publisher is a Combine value. Keep its subscriptions alive for as long as the observer needs them, and deliver UI changes on the main actor.
