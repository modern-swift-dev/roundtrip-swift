import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
    import Synchronization
#endif

package extension SessionOwner {

    /// Creates a task that downloads to a temporary file. Call it in ``perform(_:onCreate:)``.
    /// - parameter session: The session that `perform` passes
    /// - parameter completion: Receives the file, the response and the error. The file is deleted
    ///   afterwards, so move it to keep it.
    func fileDownloadTask(
        on session: URLSession,
        with request: URLRequest,
        completion: @escaping @Sendable (URL?, URLResponse?, any Error?) -> Void
    ) -> URLSessionTask {
        #if canImport(FoundationNetworking)
            downloads.task(for: request, configuration: session.configuration, receiver: FileDownload(completion: completion))
        #else
            session.downloadTask(with: request, completionHandler: completion)
        #endif
    }
}

#if canImport(FoundationNetworking)
    /// Writes a response body to a temporary file, and deletes the file when the transfer has ended.
    ///
    /// FoundationNetworking never deletes the file of a download task, and doesn't tell where it is when
    /// the task is cancelled.
    private final class FileDownload: BodyReceiver {
        private struct Output {
            var response: URLResponse
            var file: Result<FileHandle, any Error>
        }

        private let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).tmp")
        private let output = Mutex<Output?>(nil)
        private let completion: @Sendable (URL?, URLResponse?, any Error?) -> Void

        init(completion: @escaping @Sendable (URL?, URLResponse?, any Error?) -> Void) {
            self.completion = completion
        }

        func receive(_ response: URLResponse) {
            // Starts over, because an authentication retry sends another response.
            output.withLock { output in
                output = Output(response: response, file: Result {
                    try Data().write(to: file)
                    return try FileHandle(forWritingTo: file)
                })
            }
        }

        func receive(_ data: Data) -> Bool {
            output.withLock { output in
                do {
                    try output?.file.get().write(contentsOf: data)
                    return true
                } catch {
                    output?.file = .failure(error)
                    return false
                }
            }
        }

        func finish(_ error: any Error?) {
            defer { try? FileManager.default.removeItem(at: file) }
            let output = output.withLock(\.self)
            do {
                // The error of the file is the reason for the cancellation of the task.
                try output?.file.get().close()
            } catch {
                completion(nil, output?.response, error)
                return
            }
            completion(error == nil ? file : nil, output?.response, error)
        }
    }
#endif
