# Downloads

Download a file to disk, and follow its progress.

Use `download(request:to:progress:)` to move a completed download to a destination URL. The destination must be writable and should not already contain a file.

```swift
import Foundation
import RoundTrip

func downloadReport(to folder: URL, using client: HttpClient, progress: Progress) async throws -> URL {
    let destination = folder.appending(path: "report-\(UUID().uuidString).pdf")
    let request = URLRequestBuilder(string: "https://example.com/report.pdf")!
    _ = try await client.download(request: request, to: destination, progress: progress)
    return destination
}
```

The download counts as one unit of the parent `progress`, so create the parent with a total of 1, or with the number of downloads that share it. Leave the argument out when you do not show the progress.

A status outside `200..<300` throws `ApiError.invalidStatusCode`. Its `ApiResponse` holds the headers, such as `Retry-After`, and the body of the error. A download that fails or is cancelled leaves no file behind.

On Apple platforms, `download(request:destination:progress:pendingUnitCount:)` returns a Combine publisher. A status outside 200 to 299 fails with `ApiError.invalidStatusCode`, which holds the status and headers of the response. The body of a rejected response is discarded and nothing is saved at the destination, so `retry` can download the file again:

<!-- separate example -->

```swift
import Combine
import Foundation
import RoundTrip

func downloadReport(to destination: URL, using client: HttpClient) throws -> AnyCancellable {
    try client.download(request: URL(string: "https://example.com/report.pdf")!, destination: destination)
        .retry(3)
        .sink { completion in
            print(completion)
        } receiveValue: { response in
            print(response.file?.path ?? "")
        }
}
```

A file that is already at the destination makes the download fail, and is not changed. `URLSession.downloadTaskPublisher(for:destination:progress:pendingUnitCount:)` does not check the status, and saves the body of an error response too.

Use ``BackgroundHttpClient`` when an Apple app needs system-managed background transfers. Observe `finishedTask`, `finishedUpload` and `failedTask` on the main actor.

`download` and `upload` throw `ApiError.invalidURL` unless the URL has an `http` or `https` scheme and a host. `upload` also throws `ApiError.fileNotFound` unless the file is readable and regular. A client starts transfers without an earliest date, but the system may hold back a discretionary transfer; pass `isDiscretionary: false` for transfers that should not wait.

A transfer succeeds with a status from 200 to 299. Any other status, a transport error or a cancellation sets `failedTask` instead, with the reason as an ``ApiError``. The body of the server's answer is in `finishedUpload.response.data` for an upload, and in the ``ApiResponse`` of `ApiError.invalidStatusCode` for a failed transfer.

Subscribe with `sink`, which receives every event. `$finishedTask.values` skips events when several transfers finish together.

## Match transfers after a relaunch

Transfers continue while the app is not running. Give each one a `taskDescription` when you start it. The system keeps it, so after a relaunch it identifies the transfer in the events and in `runningTransfers()`. Check that list before you start a transfer again:

<!-- separate example -->

```swift
import Combine
import Foundation
import RoundTrip

@MainActor final class ReportDownloads {
    private let client = BackgroundHttpClient(name: "report-downloads")
    private var cancellables: Set<AnyCancellable> = []
    private var files: [String: URL] = [:]

    init() {
        client.$finishedTask.compactMap(\.self).sink { [weak self] download in
            guard let reportID = download.taskDescription else {
                return
            }
            self?.files[reportID] = download.file
        }
        .store(in: &cancellables)

        client.$failedTask.compactMap(\.self).sink { failure in
            print("Report \(failure.taskDescription ?? "?") failed: \(failure.error)")
        }
        .store(in: &cancellables)
    }

    func download(reportID: String, from url: URL) async throws {
        let running = await client.runningTransfers()
        guard files[reportID] == nil, !running.contains(where: { $0.taskDescription == reportID }) else {
            return
        }
        _ = try client.download(urlRequest: url, taskDescription: reportID)
    }

    func cancel(reportID: String) async {
        for transfer in await client.runningTransfers() where transfer.taskDescription == reportID {
            transfer.cancel()
        }
    }
}
```

Events also have the `taskIdentifier` of the task that `download` or `upload` returned, and the `originalURL` it started with. `requestURL` reflects redirects.

## Lifetime of a background client

Clients with the same name share one background session, which stays for the life of the process. You can release a client and create another with the same name at any time:

- Releasing a client does not cancel its transfers. Completed downloads are still moved into the download cache.
- Each live client receives the events of every transfer with its name, whichever client started it. Two live clients with the same name both receive all of them.
- An event that arrives while no client has the name goes to the next client that is created with it. Subscribe to the client right after you create it.
- The first client with a name configures the session. The other parameters of later clients with that name have no effect until the app is launched again.

Cancel a transfer explicitly by calling `cancel()` on the `URLSessionDownloadTask` or `URLSessionUploadTask` returned by the client, or on a transfer from `runningTransfers()`.

## Finish background events

The system can launch or resume the app to report the events of a session, and waits for the app to say that it has handled them. Set `completionHandler` in the application delegate, on a client with the name and parameters that the app always uses:

<!-- separate example -->

```swift
import RoundTrip
import UIKit

@MainActor enum Transfers {
    static let name = "background-transfers"
    static let client = BackgroundHttpClient(name: name)
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String
    ) async {
        guard identifier == Transfers.name else {
            return
        }
        await withCheckedContinuation { continuation in
            Transfers.client.completionHandler = { continuation.resume() }
        }
    }
}
```

The handler is called once on the main actor and then cleared, when the system has reported all events. A handler that is set after that is called at once. Clients with the same name share the handler, and it stays set when they are released. Set a new handler for each callback.
