# Downloads

[Documentation index](<doc:RoundTrip>)

Use `download(request:to:progress:)` to move a completed download to a destination URL. The destination must be writable and should not already contain a file.

```swift
let destination = try FileManager.default
    .url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    .appending(path: "report.pdf")

let request = URLRequestBuilder(string: "https://example.com/report.pdf")!
let response = try await HttpClient().download(request: request, to: destination)
try response.checkForStatusCodeValidity(validStatusCode: [200])
```

On Apple platforms, `download(request:destination:progress:pendingUnitCount:)` returns a Combine publisher. A status outside 200 to 299 fails with `ApiError.invalidStatusCode`, which holds the status and headers of the response. The body of a rejected response is discarded and nothing is saved at the destination, so `retry` can download the file again:

```swift
let cancellable = try HttpClient().download(request: request, destination: destination)
    .retry(3)
    .sink { completion in
        print(completion)
    } receiveValue: { response in
        print(response.file?.path ?? "")
    }
```

A file that is already at the destination makes the download fail, and is not changed. `URLSession.downloadTaskPublisher(for:destination:progress:pendingUnitCount:)` does not check the status, and saves the body of an error response too.

Use ``BackgroundHttpClient`` when an Apple app needs system-managed background transfers. Set its `completionHandler` from the application's background-session event callback, and observe `finishedTask`, `finishedUpload` and `failedTask` on the main actor.

`download` and `upload` throw `ApiError.invalidURL` unless the URL has an `http` or `https` scheme and a host. `upload` also throws `ApiError.fileNotFound` unless the file is readable and regular. A client starts transfers without an earliest date, but the system may hold back a discretionary transfer; pass `isDiscretionary: false` for transfers that should not wait.

A transfer succeeds with a status from 200 to 299. Any other status, a transport error or a cancellation sets `failedTask` instead, with the reason as an ``ApiError``. The body of a failed download is discarded.

Releasing a background client lets its existing transfers and delegate callbacks finish. The session then invalidates and releases its resources. Keep the client alive while observing `finishedTask`; its `completionHandler` remains available to the session until background events finish, even after the client is released. The handler is cleared and called once on the main actor; install a new handler for each background-session event callback. Completed downloads are still moved into the download cache.

Cancel a transfer explicitly by calling `cancel()` on the `URLSessionDownloadTask` or `URLSessionUploadTask` returned by the client. Releasing the client does not cancel those tasks. Retain and reuse a client for a given background-session identifier while its transfers are active; do not create a replacement session with that identifier while the previous session is finishing.
