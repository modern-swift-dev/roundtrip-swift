// The system runs a background session for a test process without a host app on macOS only.
#if os(macOS)
    import Foundation
    import LoopbackTestSupport
    @testable import RoundTrip
    import Testing

    /// What an app learns about its transfers, with real background sessions and a loopback server.
    /// On a busy Mac, the system can take a minute to start a transfer.
    @MainActor @Suite(.timeLimit(.minutes(5))) struct BackgroundHttpClientTransferTests {
        private let client = BackgroundHttpClient(name: "BackgroundHttpClientTransferTests.\(UUID())", isDiscretionary: false)

        @Test func `response of an upload contains the body`() async throws {
            let server = try LoopbackServer.start { request, connection in
                try connection.respond(status: 201, body: Data("created \(String(bytes: request.body, encoding: .utf8) ?? "")".utf8))
            }
            defer { server.stop() }
            defer { client.session.invalidateAndCancel() }
            let events = EventRecorder(client)
            let file = try makeFile()
            defer { try? FileManager.default.removeItem(at: file) }

            _ = try client.upload(request: post(server.url("/reports")), file: file)

            let response = try await events.nextUpload().response
            #expect(response.statusCode == 201)
            #expect(response.data == Data("created report".utf8))
        }

        @Test func `response of a failed transfer contains the body`() async throws {
            let server = try LoopbackServer.start { request, connection in
                try connection.respond(status: 422, body: Data("reason for \(request.path)".utf8))
            }
            defer { server.stop() }
            defer { client.session.invalidateAndCancel() }
            let events = EventRecorder(client)
            let file = try makeFile()
            defer { try? FileManager.default.removeItem(at: file) }

            _ = try client.upload(request: post(server.url("/upload")), file: file)
            #expect(try await body(of: events.nextFailure()) == "reason for /upload")

            _ = try client.download(urlRequest: server.url("/download"))
            #expect(try await body(of: events.nextFailure()) == "reason for /download")
        }

        @Test func `events identify the transfer they belong to`() async throws {
            let server = try LoopbackServer.start { request, connection in
                switch request.path {
                    case "/start": try connection.respond(status: 307, headers: ["Location": "/end"])
                    case "/end": try connection.respond(status: 200)
                    default: try connection.respond(status: 500)
                }
            }
            defer { server.stop() }
            defer { client.session.invalidateAndCancel() }
            let events = EventRecorder(client)
            let file = try makeFile()
            defer { try? FileManager.default.removeItem(at: file) }

            let download = try client.download(urlRequest: server.url("/start"), taskDescription: "download")
            let finishedTask = try await events.nextFinishedTask()
            try FileManager.default.removeItem(at: finishedTask.file)
            #expect(finishedTask.taskIdentifier == download.taskIdentifier)
            #expect(finishedTask.taskDescription == "download")
            #expect(finishedTask.originalURL == server.url("/start"))
            #expect(finishedTask.requestURL == server.url("/end"))

            let upload = try client.upload(request: post(server.url("/start")), file: file, taskDescription: "upload")
            let finishedUpload = try await events.nextUpload()
            #expect(finishedUpload.taskIdentifier == upload.taskIdentifier)
            #expect(finishedUpload.taskDescription == "upload")
            #expect(finishedUpload.originalURL == server.url("/start"))

            let failing = try client.upload(request: post(server.url("/fail")), file: file)
            let failure = try await events.nextFailure()
            #expect(failure.taskIdentifier == failing.taskIdentifier)
            #expect(failure.taskDescription == nil)
            #expect(failure.originalURL == server.url("/fail"))
        }

        @Test func `running transfers can be listed and cancelled`() async throws {
            let server = try LoopbackServer.start { _, connection in connection.waitForClose() }
            defer { server.stop() }
            defer { client.session.invalidateAndCancel() }
            let events = EventRecorder(client)
            #expect(await client.runningTransfers().isEmpty)
            let first = try client.download(urlRequest: server.url("/file"), taskDescription: "first")
            let second = try client.download(urlRequest: server.url("/file"), taskDescription: "second")

            let transfers = await client.runningTransfers()
            #expect(Set(transfers.map(\.taskIdentifier)) == [first.taskIdentifier, second.taskIdentifier])
            let transfer = try #require(transfers.first { $0.taskDescription == "second" })
            #expect(transfer.taskIdentifier == second.taskIdentifier)
            #expect(transfer.originalURL == server.url("/file"))
            transfer.cancel()

            let failure = try await events.nextFailure()
            #expect(failure.taskIdentifier == second.taskIdentifier)
            guard case .cancelled = failure.error else {
                throw failure.error
            }
            #expect(await client.runningTransfers().map(\.taskDescription) == ["first"])
        }

        private func body(of failure: BackgroundHttpClient.BackgroundFailure) throws -> String? {
            guard case let .invalidStatusCode(422, response?) = failure.error else {
                throw failure.error
            }
            return response.data.flatMap { String(bytes: $0, encoding: .utf8) }
        }

        /// A file that says "report". The test removes it.
        private func makeFile() throws -> URL {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("background-upload-\(UUID()).txt")
            try Data("report".utf8).write(to: file)
            return file
        }

        private func post(_ url: URL) -> URLRequest {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            return request
        }
    }
#endif
