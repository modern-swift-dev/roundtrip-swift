#if canImport(Combine)
    import Combine
    import Foundation
    import RoundTrip
    import Testing

    /// Records the events of a client, so that a test can wait for each of them.
    ///
    /// The time limit of the test ends the wait for an event that never comes.
    @MainActor final class EventRecorder {
        private enum Event: Sendable {
            case downloaded(BackgroundHttpClient.BackgroundTask)
            case uploaded(BackgroundHttpClient.BackgroundUpload)
            case failed(BackgroundHttpClient.BackgroundFailure)
        }

        private let events: AsyncStream<Event>
        private var cancellables: Set<AnyCancellable> = []

        init(_ client: BackgroundHttpClient) {
            let (events, continuation) = AsyncStream<Event>.makeStream()
            self.events = events
            client.$finishedTask.compactMap(\.self).sink { continuation.yield(.downloaded($0)) }.store(in: &cancellables)
            client.$finishedUpload.compactMap(\.self).sink { continuation.yield(.uploaded($0)) }.store(in: &cancellables)
            client.$failedTask.compactMap(\.self).sink { continuation.yield(.failed($0)) }.store(in: &cancellables)
        }

        func nextFailure() async throws -> BackgroundHttpClient.BackgroundFailure {
            guard case let .failed(failure) = try #require(await next()) else {
                throw UnexpectedEvent()
            }
            return failure
        }

        func nextUpload() async throws -> BackgroundHttpClient.BackgroundUpload {
            guard case let .uploaded(upload) = try #require(await next()) else {
                throw UnexpectedEvent()
            }
            return upload
        }

        /// The test removes the file of the download.
        func nextFinishedTask() async throws -> BackgroundHttpClient.BackgroundTask {
            guard case let .downloaded(download) = try #require(await next()) else {
                throw UnexpectedEvent()
            }
            return download
        }

        /// Waits for the next download, removes its file and returns its content.
        func nextDownload() async throws -> String {
            let file = try await nextFinishedTask().file
            defer { try? FileManager.default.removeItem(at: file) }
            return try String(contentsOf: file, encoding: .utf8)
        }

        private func next() async -> Event? {
            var iterator = events.makeAsyncIterator()
            return await iterator.next()
        }

        private struct UnexpectedEvent: Error {}
    }
#endif
