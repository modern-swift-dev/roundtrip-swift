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
            case failed(BackgroundHttpClient.BackgroundFailure)
        }

        private let events: AsyncStream<Event>
        private var cancellables: Set<AnyCancellable> = []

        init(_ client: BackgroundHttpClient) {
            let (events, continuation) = AsyncStream<Event>.makeStream()
            self.events = events
            client.$finishedTask.compactMap(\.self).sink { continuation.yield(.downloaded($0)) }.store(in: &cancellables)
            client.$failedTask.compactMap(\.self).sink { continuation.yield(.failed($0)) }.store(in: &cancellables)
        }

        /// Waits for the next failure, and returns its error.
        func nextError() async throws -> ApiError {
            guard case let .failed(failure) = try #require(await next()) else {
                throw UnexpectedEvent()
            }
            return failure.error
        }

        /// Waits for the next download, and returns its file.
        func nextFile() async throws -> URL {
            guard case let .downloaded(download) = try #require(await next()) else {
                throw UnexpectedEvent()
            }
            return download.file
        }

        /// Waits for the next download, removes its file and returns its content.
        func nextDownload() async throws -> String {
            let file = try await nextFile()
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
