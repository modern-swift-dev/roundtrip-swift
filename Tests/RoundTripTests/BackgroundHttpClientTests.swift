#if !os(Linux)
    import Foundation
    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif
    @testable import RoundTrip
    import Synchronization
    import Testing

    @MainActor @Suite(.serialized) struct BackgroundHttpClientTests {

        @Test func `download completion is exposed to Objective-C delegate dispatch`() {
            #expect(BackgroundHttpClient.instancesRespond(
                to: #selector(URLSessionDownloadDelegate.urlSession(_:downloadTask:didFinishDownloadingTo:))
            ))
            #expect(BackgroundHttpClient.instancesRespond(
                to: #selector(URLSessionTaskDelegate.urlSession(_:task:didFinishCollecting:))
            ))
        }

        @Test func `init stores initial published state and completion handler can run`() {
            let client = BackgroundHttpClient(
                name: "BackgroundHttpClientTests.\(UUID().uuidString)",
                timeoutForRequest: 10,
                timeoutForResource: 20,
                httpShouldUsePipelining: true,
                allowsCellularAccess: false,
                httpShouldSetCookies: false,
                waitsForConnectivity: false,
                sessionSendsLaunchEvents: false,
                isDiscretionary: false,
                requestCachePolicy: .reloadIgnoringLocalCacheData,
                urlCache: URLCache(memoryCapacity: 0, diskCapacity: 0)
            )

            client.completionHandler = {}

            #expect(client.finishedTask == nil)
            #expect(client.completionHandler != nil)
        }

        @Test func `upload missing file throws before starting transfer`() {
            let client = BackgroundHttpClient(name: "BackgroundHttpClientTests.missing.\(UUID().uuidString)")
            let missingFile = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension("txt")

            #expect(throws: ApiError.self) {
                try client.upload(
                    request: SimpleBackgroundRequest(url: try requestURL()),
                    file: missingFile
                )
            }
        }

        @Test func `releasing background client does not leave delegate cycle`() {
            var client: BackgroundHttpClient? = BackgroundHttpClient(name: "BackgroundHttpClientTests.release.\(UUID())")
            let isReleased = { [weak client] in client == nil }
            client = nil
            #expect(isReleased())
        }

        @Test func `independent delegate preserves completed download`() throws {
            let completed = Mutex<BackgroundHttpClient.BackgroundTask?>(nil)
            let delegate = BackgroundSessionDelegate { event in
                if case let .downloaded(task) = event {
                    completed.withLock { $0 = task }
                }
            }
            let name = "BackgroundHttpClientTests.persistence.\(UUID())"
            let session = URLSession(configuration: .background(withIdentifier: name))
            defer { session.invalidateAndCancel() }
            let task = session.downloadTask(with: try requestURL())
            let source = FileManager.default.temporaryDirectory.appendingPathComponent("background-\(UUID()).txt")
            let payload = Data("completed download".utf8)
            try payload.write(to: source)
            defer { try? FileManager.default.removeItem(at: source) }

            delegate.urlSession(session, downloadTask: task, didFinishDownloadingTo: source)

            let result = try #require(completed.withLock { $0 })
            defer { try? FileManager.default.removeItem(at: result.file) }
            #expect(result.sessionId == name)
            #expect(result.requestURL == task.currentRequest?.url)
            #expect(try Data(contentsOf: result.file) == payload)
            #expect(!FileManager.default.fileExists(atPath: source.path))
        }

        @Test func `completion reports failures and uploads`() throws {
            let events = Mutex<[BackgroundSessionDelegate.Event]>([])
            let delegate = BackgroundSessionDelegate { event in events.withLock { $0.append(event) } }
            let name = "BackgroundHttpClientTests.completion.\(UUID())"
            let session = URLSession(configuration: .background(withIdentifier: name))
            defer { session.invalidateAndCancel() }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("background-upload-\(UUID()).txt")
            try Data("upload".utf8).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            let download = session.downloadTask(with: try requestURL())
            let upload = session.uploadTask(with: URLRequest(url: try requestURL()), fromFile: file)

            delegate.urlSession(session, task: download, didCompleteWithError: URLError(.timedOut))
            delegate.urlSession(session, task: download, didCompleteWithError: nil)
            delegate.urlSession(session, task: upload, didCompleteWithError: nil)

            let received = events.withLock { $0 }
            try #require(received.count == 2)
            guard case let .failed(failure) = received[0], case .networkUnreachable = failure.error else {
                Issue.record("Expected a failure, got \(received[0])")
                return
            }
            #expect(failure.sessionId == name)
            #expect(failure.requestURL == download.currentRequest?.url)
            guard case let .uploaded(finished) = received[1] else {
                Issue.record("Expected an upload, got \(received[1])")
                return
            }
            #expect(finished.requestURL == upload.currentRequest?.url)
        }

        @Test(arguments: [200, 204, 304, 404, 500]) func `error status is a failure`(status: Int) throws {
            let response = HTTPURLResponse(url: try requestURL(), statusCode: status, httpVersion: nil, headerFields: nil)
            let failure = BackgroundSessionDelegate.failure(error: nil, response: response)
            if (200 ..< 300).contains(status) {
                #expect(failure == nil)
            } else if case let .invalidStatusCode(code, _)? = failure {
                #expect(code == status)
            } else {
                Issue.record("Expected an invalid status, got \(String(describing: failure))")
            }
        }

        @Test(.timeLimit(.minutes(1))) func `completes background events once on main actor`() async {
            let delegate = BackgroundSessionDelegate { _ in }
            let (events, continuation) = AsyncStream<Void>.makeStream()
            defer { continuation.finish() }
            let invocationCount = Mutex(0)
            delegate.completionHandlerState.withLock { handler in
                handler = {
                    MainActor.assertIsolated()
                    invocationCount.withLock { $0 += 1 }
                    continuation.yield(())
                }
            }

            await Task.detached {
                delegate.completeBackgroundEvents()
                delegate.completeBackgroundEvents()
            }.value
            var iterator = events.makeAsyncIterator()
            _ = await iterator.next()
            #expect(invocationCount.withLock { $0 } == 1)
            #expect(delegate.completionHandlerState.withLock { $0 == nil })
        }

        private func requestURL() throws -> URL {
            try #require(URL(string: "https://example.com/upload"))
        }
    }

    private struct SimpleBackgroundRequest: URLRequestConvertible {
        let url: URL

        func buildRequest(baseUrl _: URL?, encoder _: JSONEncoder) throws -> URLRequest {
            URLRequest(url: url)
        }
    }
#endif
