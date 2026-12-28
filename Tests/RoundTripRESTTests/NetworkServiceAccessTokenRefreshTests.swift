#if canImport(Combine)
    import Foundation
    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif
    import RoundTrip
    @testable import RoundTripREST
    import Testing

    @Suite(.serialized) struct NetworkServiceAccessTokenRefreshTests {
        @Test func `retries bearer request once with refreshed token`() async throws {
            let requests = RefreshRequestRecorder(behavior: .acceptReplacementToken)
            let refresher = RefreshStubRefresher(replacementToken: "replacement-token", refreshURL: refreshURL)
            let service = makeService(requests: requests, refresher: refresher)

            let response = try await service.execute(request: request(token: "expired-token"))

            #expect(response.statusCode == 200)
            #expect(requests.paths == ["/resource", "/refresh", "/resource"])
            #expect(requests.authorizationHeaders == ["Bearer expired-token", nil, "Bearer replacement-token"])
            #expect(await refresher.failedTokens == ["expired-token"])
        }

        @Test func `does not refresh request without bearer authentication`() async throws {
            let requests = RefreshRequestRecorder(behavior: .alwaysUnauthorized)
            let refresher = RefreshStubRefresher(replacementToken: "replacement-token")
            let service = makeService(requests: requests, refresher: refresher)

            let response = try await service.execute(request: request(token: nil))

            #expect(response.statusCode == 401)
            #expect(requests.authorizationHeaders == [nil])
            #expect(await refresher.failedTokens.isEmpty)
        }

        @Test func `limits request to one retry`() async throws {
            let requests = RefreshRequestRecorder(behavior: .alwaysUnauthorized)
            let refresher = RefreshStubRefresher(replacementToken: "replacement-token")
            let service = makeService(requests: requests, refresher: refresher)

            let response = try await service.execute(request: request(token: "expired-token"))

            #expect(response.statusCode == 401)
            #expect(requests.authorizationHeaders == ["Bearer expired-token", "Bearer replacement-token"])
            #expect(await refresher.failedTokens == ["expired-token"])
        }

        @Test func `coalesces concurrent refreshes for the same failed token`() async throws {
            let requests = RefreshRequestRecorder(behavior: .acceptReplacementToken)
            let refresher = RefreshStubRefresher(
                replacementToken: "replacement-token",
                delay: .milliseconds(100)
            )
            let service = makeService(requests: requests, refresher: refresher)

            try await withThrowingTaskGroup(of: ApiResponse.self) { group in
                for _ in 0 ..< 5 {
                    group.addTask {
                        try await service.execute(request: request(token: "expired-token"))
                    }
                }
                for try await response in group {
                    #expect(response.statusCode == 200)
                }
            }

            #expect(await refresher.failedTokens == ["expired-token"])
        }

        @Test(arguments: [false, true])
        func `coalesced waiters receive nil or failure`(shouldFail: Bool) async {
            let requests = RefreshRequestRecorder(behavior: .alwaysUnauthorized)
            let refresher = RefreshStubRefresher(
                replacementToken: nil,
                delay: .milliseconds(100),
                shouldFail: shouldFail
            )
            let service = makeService(requests: requests, refresher: refresher)

            await withTaskGroup(of: Void.self) { group in
                for _ in 0 ..< 5 {
                    group.addTask {
                        do {
                            let response = try await service.execute(request: request(token: "expired-token"))
                            #expect(!shouldFail)
                            #expect(response.statusCode == 401)
                        } catch {
                            #expect(shouldFail)
                            #expect((error as? URLError)?.code == .cannotConnectToHost)
                        }
                    }
                }
            }
            #expect(await refresher.failedTokens == ["expired-token"])

            // A completed refresh must leave no stale result for the next request.
            _ = try? await service.execute(request: request(token: "expired-token"))
            #expect(await refresher.failedTokens == ["expired-token", "expired-token"])
        }

        @Test func `cancelling request that started refresh keeps waiters alive`() async throws {
            let requests = RefreshRequestRecorder(behavior: .acceptReplacementToken)
            let gate = RefreshGate()
            let refresher = RefreshStubRefresher(
                replacementToken: "replacement-token",
                delay: .milliseconds(1),
                gate: gate,
                refreshURL: refreshURL
            )
            let service = makeService(requests: requests, refresher: refresher)
            let first = Task {
                try await service.execute(request: request(token: "expired-token"))
            }
            while await refresher.failedTokens.isEmpty {
                try await Task.sleep(for: .milliseconds(5))
            }
            let waiter = Task {
                try await service.execute(request: request(token: "expired-token"))
            }
            while requests.authorizationHeaders.count(where: { $0 == "Bearer expired-token" }) < 2 {
                try await Task.sleep(for: .milliseconds(5))
            }
            // Give the waiter's 401 time to arrive so it joins the refresh.
            try await Task.sleep(for: .milliseconds(500))

            first.cancel()

            let error = await #expect(throws: ApiError.self) {
                _ = try await first.value
            }
            #expect(error.isCancelled)
            await gate.open()
            #expect(try await waiter.value.statusCode == 200)
            #expect(await refresher.failedTokens == ["expired-token"])
        }

        @Test func `cancelling coalesced waiter throws cancellation`() async throws {
            let requests = RefreshRequestRecorder(behavior: .acceptReplacementToken)
            let gate = RefreshGate()
            let refresher = RefreshStubRefresher(replacementToken: "replacement-token", gate: gate)
            let service = makeService(requests: requests, refresher: refresher)
            let first = Task {
                try await service.execute(request: request(token: "expired-token"))
            }
            while await refresher.failedTokens.isEmpty {
                try await Task.sleep(for: .milliseconds(5))
            }
            let waiter = Task {
                try await service.execute(request: request(token: "expired-token"))
            }
            // The refresh stays open until the gate opens. Wait for the waiter's request to reach
            // the server, then give its 401 time to arrive so the waiter joins the refresh.
            while requests.authorizationHeaders.count(where: { $0 == "Bearer expired-token" }) < 2 {
                try await Task.sleep(for: .milliseconds(5))
            }
            try await Task.sleep(for: .milliseconds(500))

            waiter.cancel()

            let error = await #expect(throws: ApiError.self) {
                _ = try await waiter.value
            }
            #expect(error.isCancelled)
            await gate.open()
            #expect(try await first.value.statusCode == 200)
            #expect(await refresher.failedTokens == ["expired-token"])
        }

        // watchOS upload tasks bypass custom URLProtocol handlers and reach the network.
        #if !os(watchOS)
            @Test func `retries file upload with refreshed token`() async throws {
                let requests = RefreshRequestRecorder(behavior: .acceptReplacementToken)
                let refresher = RefreshStubRefresher(replacementToken: "replacement-token")
                let service = makeService(requests: requests, refresher: refresher)
                let fileURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("roundtrip-refresh-upload-\(UUID().uuidString)")
                try Data("upload".utf8).write(to: fileURL)
                defer { try? FileManager.default.removeItem(at: fileURL) }
                var uploadRequest = request(token: "expired-token")
                uploadRequest.httpMethod = "POST"

                let response = try await service.upload(
                    request: uploadRequest,
                    fileUrl: fileURL,
                    timeout: 60,
                    progress: nil
                )

                #expect(response.statusCode == 200)
                #expect(requests.authorizationHeaders == ["Bearer expired-token", "Bearer replacement-token"])
            }

            @Test func `retains multipart body through refresh and cleans after retry`() async throws {
                let builder = try #require(try MultipartBody.Builder())
                builder.addPart(name: "message", part: .init(name: "message", text: "hello"))
                let body = try builder.build()
                defer { body.cleanup() }
                let expectedData = try Data(contentsOf: body.url)
                let requests = RefreshRequestRecorder(behavior: .acceptReplacementToken)
                let refresher = MultipartCheckingRefresher(bodyURL: body.url)
                let service = makeService(requests: requests, refresher: refresher)
                var uploadRequest = request(token: "expired-token")
                uploadRequest.httpMethod = "POST"

                let response = try await service.multiPartUpload(
                    request: uploadRequest,
                    body: body,
                    timeout: 60,
                    progress: nil
                )

                #expect(response.statusCode == 200)
                #expect(await refresher.dataDuringRefresh == expectedData)
                #expect(requests.authorizationHeaders == ["Bearer expired-token", "Bearer replacement-token"])
                #expect(!FileManager.default.fileExists(atPath: body.url.path))
            }

            @Test func `cleans multipart body when refresh throws`() async throws {
                let builder = try #require(try MultipartBody.Builder())
                builder.addPart(name: "message", part: .init(name: "message", text: "hello"))
                let body = try builder.build()
                defer { body.cleanup() }
                let requests = RefreshRequestRecorder(behavior: .alwaysUnauthorized)
                let refresher = MultipartCheckingRefresher(bodyURL: body.url, shouldFail: true)
                let service = makeService(requests: requests, refresher: refresher)
                var uploadRequest = request(token: "expired-token")
                uploadRequest.httpMethod = "POST"

                await #expect(throws: URLError.self) {
                    _ = try await service.multiPartUpload(request: uploadRequest, body: body, progress: nil)
                }

                #expect(await refresher.dataDuringRefresh != nil)
                #expect(!FileManager.default.fileExists(atPath: body.url.path))
                #expect(requests.authorizationHeaders == ["Bearer expired-token"])
            }
        #endif

        @Test func `nil refresher preserves standard behavior`() async throws {
            let requests = RefreshRequestRecorder(behavior: .alwaysUnauthorized)
            let service = makeService(requests: requests, refresher: nil)

            let response = try await service.execute(request: request(token: "expired-token"))

            #expect(response.statusCode == 401)
            #expect(requests.authorizationHeaders == ["Bearer expired-token"])
        }

        @Test func `exposes trust policy initializers`() {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 42
            let defaultService = NetworkService(configuration: configuration)
            let localService = NetworkService(
                configuration: configuration,
                serverTrustPolicy: .trustAllCertificates
            )

            #expect(defaultService.session.configuration.timeoutIntervalForRequest == 42)
            #expect(localService.session.configuration.timeoutIntervalForRequest == 42)
            defaultService.invalidate()
            localService.invalidate()
        }

        private var refreshURL: URL {
            URL(string: "https://roundtrip.example.com/refresh")!
        }

        private func makeService(
            requests: RefreshRequestRecorder,
            refresher: any AccessTokenRefresher?
        ) -> NetworkService {
            RefreshURLProtocol.requests = requests
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [RefreshURLProtocol.self]
            return NetworkService(
                configuration: configuration,
                accessTokenRefresher: refresher
            )
        }

        private func request(token: String?) -> URLRequest {
            var request = URLRequest(url: URL(string: "https://roundtrip.example.com/resource")!)
            if let token {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            return request
        }
    }

    private actor MultipartCheckingRefresher: AccessTokenRefresher {
        let bodyURL: URL
        let shouldFail: Bool
        private(set) var dataDuringRefresh: Data?

        init(bodyURL: URL, shouldFail: Bool = false) {
            self.bodyURL = bodyURL
            self.shouldFail = shouldFail
        }

        func refreshAccessToken(after _: String, execute _: @escaping NetworkRequestExecutor) async throws -> String? {
            dataDuringRefresh = try Data(contentsOf: bodyURL)
            if shouldFail {
                throw URLError(.cannotConnectToHost)
            }
            return "replacement-token"
        }
    }

    private actor RefreshStubRefresher: AccessTokenRefresher {
        private(set) var failedTokens: [String] = []
        private let replacementToken: String?
        private let delay: Duration?
        private let gate: RefreshGate?
        private let refreshURL: URL?
        private let shouldFail: Bool

        init(
            replacementToken: String?,
            delay: Duration? = nil,
            gate: RefreshGate? = nil,
            refreshURL: URL? = nil,
            shouldFail: Bool = false
        ) {
            self.replacementToken = replacementToken
            self.delay = delay
            self.gate = gate
            self.refreshURL = refreshURL
            self.shouldFail = shouldFail
        }

        func refreshAccessToken(
            after failedAccessToken: String,
            execute: @escaping NetworkRequestExecutor
        ) async throws -> String? {
            failedTokens.append(failedAccessToken)
            if let delay {
                try await Task.sleep(for: delay)
            }
            if let gate {
                await gate.wait()
            }
            if shouldFail {
                throw URLError(.cannotConnectToHost)
            }
            if let refreshURL {
                _ = try await execute(URLRequest(url: refreshURL))
            }
            return replacementToken
        }
    }

    /// Holds a refresh open until the test opens it.
    private actor RefreshGate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            guard !isOpen else {
                return
            }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            isOpen = true
            waiters.forEach { $0.resume() }
            waiters.removeAll()
        }
    }

    private final class RefreshRequestRecorder: @unchecked Sendable {
        enum Behavior: Sendable {
            case acceptReplacementToken
            case alwaysUnauthorized
        }

        private let lock = NSLock()
        private let behavior: Behavior
        private var storedAuthorizationHeaders: [String?] = []
        private var storedPaths: [String] = []

        var authorizationHeaders: [String?] {
            lock.withLock { storedAuthorizationHeaders }
        }

        var paths: [String] {
            lock.withLock { storedPaths }
        }

        init(behavior: Behavior) {
            self.behavior = behavior
        }

        func response(for request: URLRequest) -> (status: Int, data: Data) {
            lock.withLock {
                let authorization = request.value(forHTTPHeaderField: "Authorization")
                storedAuthorizationHeaders.append(authorization)
                storedPaths.append(request.url?.path ?? "")
                if request.url?.path == "/refresh" {
                    return (200, Data())
                }
                switch behavior {
                    case .acceptReplacementToken:
                        return (authorization == "Bearer replacement-token" ? 200 : 401, Data())
                    case .alwaysUnauthorized:
                        return (401, Data())
                }
            }
        }
    }

    private class RefreshURLProtocol: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var requests: RefreshRequestRecorder?

        override class func canInit(with _: URLRequest) -> Bool {
            true
        }

        override class func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }

        override func startLoading() {
            guard let requests = Self.requests,
                  let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let result = requests.response(for: request)
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: result.status,
                httpVersion: "HTTP/1.1",
                headerFields: [:]
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: result.data)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }
#endif
