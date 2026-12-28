#if !os(Linux)
    import Foundation
    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif
    import OSLog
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
            defer { client.session.invalidateAndCancel() }

            client.completionHandler = {}

            #expect(client.finishedTask == nil)
            #expect(client.completionHandler != nil)
        }

        @Test func `upload missing file throws before starting transfer`() {
            let client = BackgroundHttpClient(name: "BackgroundHttpClientTests.missing.\(UUID().uuidString)")
            defer { client.session.invalidateAndCancel() }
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
            let session = client?.session
            defer { session?.invalidateAndCancel() }
            let isReleased = { [weak client] in client == nil }
            client = nil
            #expect(isReleased())
        }

        @Test func `independent delegate preserves completed download`() throws {
            let name = "BackgroundHttpClientTests.persistence.\(UUID())"
            let completed = Mutex<BackgroundHttpClient.BackgroundTask?>(nil)
            let delegate = BackgroundSessionDelegate(name: name) { event in
                if case let .downloaded(task) = event {
                    completed.withLock { $0 = task }
                }
            }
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
            let name = "BackgroundHttpClientTests.completion.\(UUID())"
            let events = Mutex<[BackgroundSessionDelegate.Event]>([])
            let delegate = BackgroundSessionDelegate(name: name) { event in events.withLock { $0.append(event) } }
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
            let delegate = BackgroundSessionDelegate(name: "BackgroundHttpClientTests") { _ in }
            let (events, continuation) = AsyncStream<Void>.makeStream()
            defer { continuation.finish() }
            let invocationCount = Mutex(0)
            delegate.completionHandler = {
                MainActor.assertIsolated()
                invocationCount.withLock { $0 += 1 }
                continuation.yield(())
            }

            await Task.detached {
                delegate.completeBackgroundEvents()
                delegate.completeBackgroundEvents()
            }.value
            var iterator = events.makeAsyncIterator()
            _ = await iterator.next()
            #expect(invocationCount.withLock { $0 } == 1)
            #expect(delegate.completionHandler == nil)
        }

        @Test func `delegate queue has utility priority`() {
            let client = BackgroundHttpClient(name: "BackgroundHttpClientTests.queue.\(UUID())")
            defer { client.session.invalidateAndCancel() }
            #expect(client.session.delegateQueue.underlyingQueue?.qos == .utility)
        }

        @Test func `transfers have no earliest start`() throws {
            let client = BackgroundHttpClient(name: "BackgroundHttpClientTests.start.\(UUID())")
            defer { client.session.invalidateAndCancel() }
            let file = try temporaryFile()
            defer { try? FileManager.default.removeItem(at: file) }

            let download = try client.download(urlRequest: requestURL())
            let upload = try client.upload(request: requestURL(), file: file)

            #expect(download.earliestBeginDate == nil)
            #expect(upload.earliestBeginDate == nil)
        }

        @Test(arguments: ["example.com/file", "/file", "ftp://example.com/file", "file:///file", "https:///file", "https:file"])
        func `transfer without an HTTP URL throws invalid URL`(string: String) throws {
            let client = BackgroundHttpClient(name: "BackgroundHttpClientTests.url.\(UUID())")
            defer { client.session.invalidateAndCancel() }
            let request = SimpleBackgroundRequest(url: try #require(URL(string: string)))
            let file = try temporaryFile()
            defer { try? FileManager.default.removeItem(at: file) }

            expectInvalidURL { try client.download(urlRequest: request) }
            expectInvalidURL { try client.upload(request: request, file: file) }
        }

        @Test func `scheme of a transfer is case insensitive`() throws {
            let client = BackgroundHttpClient(name: "BackgroundHttpClientTests.scheme.\(UUID())")
            defer { client.session.invalidateAndCancel() }
            let request = SimpleBackgroundRequest(url: try #require(URL(string: "HTTPS://example.com/file")))
            #expect(throws: Never.self) { try client.download(urlRequest: request) }
        }

        @Test func `upload of a directory or an unreadable file throws file not found`() throws {
            let client = BackgroundHttpClient(name: "BackgroundHttpClientTests.file.\(UUID())")
            defer { client.session.invalidateAndCancel() }
            let unreadable = try temporaryFile()
            defer { try? FileManager.default.removeItem(at: unreadable) }
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)

            for file in [FileManager.default.temporaryDirectory, unreadable] {
                do {
                    _ = try client.upload(request: requestURL(), file: file)
                    Issue.record("Expected an error for \(file.path)")
                } catch let ApiError.fileNotFound(url) {
                    #expect(url == file)
                }
            }
        }

        @Test func `upload accepts a symbolic link to a file`() throws {
            let client = BackgroundHttpClient(name: "BackgroundHttpClientTests.link.\(UUID())")
            defer { client.session.invalidateAndCancel() }
            let file = try temporaryFile()
            defer { try? FileManager.default.removeItem(at: file) }
            let link = FileManager.default.temporaryDirectory.appendingPathComponent("background-link-\(UUID())")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            defer { try? FileManager.default.removeItem(at: link) }

            let task = try client.upload(request: requestURL(), file: link)

            #expect(task.countOfBytesClientExpectsToSend == 6)
        }

        /// Reading the log takes seconds, which would block the other tests on the main actor.
        @Test nonisolated func `transfer that ends without a request is logged`() throws {
            let name = "BackgroundHttpClientTests.log.\(UUID())"
            let start = Date()
            let session = URLSession(configuration: .background(withIdentifier: name))
            defer { session.invalidateAndCancel() }
            // A background session creates a task without a request for a URL without a scheme.
            let task = session.downloadTask(with: try #require(URL(string: "example.com/file")))
            try #require(task.currentRequest == nil)

            BackgroundSessionDelegate(name: name) { _ in }.urlSession(session, task: task, didCompleteWithError: URLError(.unsupportedURL))

            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let entries = try store
                .getEntries(at: store.position(date: start), matching: NSPredicate(format: "subsystem == %@ AND composedMessage CONTAINS %@", "RoundTrip", name))
            #expect(entries.contains { $0.composedMessage.contains("NSURLErrorDomain -1002") })
        }

        @Test(.timeLimit(.minutes(1))) func `completion handler that is set late is called at once`() async {
            let delegate = BackgroundSessionDelegate(name: "BackgroundHttpClientTests") { _ in }
            delegate.completeBackgroundEvents()

            let (calls, continuation) = AsyncStream<Void>.makeStream()
            delegate.completionHandler = {
                MainActor.assertIsolated()
                continuation.yield()
            }

            var iterator = calls.makeAsyncIterator()
            #expect(await iterator.next() != nil)
            #expect(delegate.completionHandler == nil)
        }

        @Test func `completion handler waits for the end of a new round of events`() async throws {
            let name = "BackgroundHttpClientTests.round.\(UUID())"
            let delegate = BackgroundSessionDelegate(name: name) { _ in }
            let session = URLSession(configuration: .background(withIdentifier: name))
            defer { session.invalidateAndCancel() }
            let task = session.downloadTask(with: try requestURL())
            delegate.completeBackgroundEvents()

            delegate.urlSession(session, task: task, didCompleteWithError: nil)
            delegate.completionHandler = {}
            #expect(delegate.completionHandler != nil)

            delegate.completeBackgroundEvents()
            #expect(delegate.completionHandler == nil)

            // The handler of the round was called, so the next one waits for another round.
            delegate.completionHandler = {}
            #expect(delegate.completionHandler != nil)
        }

        private func expectInvalidURL(sourceLocation: SourceLocation = #_sourceLocation, _ transfer: () throws -> URLSessionTask) {
            do {
                _ = try transfer()
                Issue.record("Expected an error", sourceLocation: sourceLocation)
            } catch ApiError.invalidURL {
                // Expected.
            } catch {
                Issue.record(error, sourceLocation: sourceLocation)
            }
        }

        private func temporaryFile() throws -> URL {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("background-upload-\(UUID()).txt")
            try Data("upload".utf8).write(to: file)
            return file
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
