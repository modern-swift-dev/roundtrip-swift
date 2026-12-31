#if canImport(Mocker)
    import Combine
    import Foundation
    #if canImport(FoundationNetworking)
        import FoundationNetworking
    #endif
    import Mocker
    import RoundTrip
    @testable import RoundTripREST
    import Testing

    private struct RESTBaseURLProvider: BaseURLProvider { let baseURL: URL? }
    private struct RESTApiKeyProvider: ApiKeyProvider { let apiKey: String? }
    private struct RESTHeaderProvider: DefaultHttpHeaderProvider {
        let headers: [String: String]
        func provideDefaultHeaders() -> [String: String] {
            headers
        }
    }

    private struct RESTRequest: URLRequestConvertible {
        let path: String
        let method: String
        init(path: String, method: String = "GET") {
            self.path = path; self.method = method
        }

        func buildRequest(baseUrl: URL?, encoder _: JSONEncoder) throws -> URLRequest {
            guard let baseUrl else {
                throw ApiError.invalidURL
            }
            var request = URLRequest(url: baseUrl.appendingPathComponent(path))
            request.httpMethod = method
            return request
        }
    }

    private struct RESTResponse: Codable, Equatable { let id: Int; let name: String }
    private struct RESTMultipartRequest: URLRequestConvertible, MultipartBodyConvertible {
        let body: MultipartBody?
        let error: any Error?
        func buildRequest(baseUrl: URL?, encoder _: JSONEncoder) throws -> URLRequest {
            guard let baseUrl else {
                throw ApiError.invalidURL
            }
            var request = URLRequest(url: baseUrl.appendingPathComponent("upload"))
            request.httpMethod = "POST"
            return request
        }

        func multiPartBody(encoder _: JSONEncoder) throws -> MultipartBody {
            if let error {
                throw error
            }
            guard let body else {
                throw ApiError.requestEncodingFailed
            }
            return body
        }
    }

    private struct RESTTimedMultipartRequest: URLRequestConvertible, MultipartBodyConvertible {
        let request: URLRequest
        let body: MultipartBody

        func buildRequest(baseUrl _: URL?, encoder _: JSONEncoder) throws -> URLRequest {
            request
        }

        func multiPartBody(encoder _: JSONEncoder) throws -> MultipartBody {
            body
        }
    }

    private final class RESTStubNetworkService: NetworkServiceProtocol, @unchecked Sendable {
        let httpHeaders = Empty<[AnyHashable: Any], Never>().eraseToAnyPublisher()
        let session = URLSession(configuration: .ephemeral)
        var executeResponse = ApiResponse(status: 200)
        var uploadResponse = ApiResponse(status: 201)
        var multipartResponse = ApiResponse(status: 201)
        private(set) var uploadedRequest: URLRequest?
        private(set) var multipartRequest: URLRequest?
        private(set) var timeouts: [TimeInterval] = []
        func execute(request _: URLRequest) async throws -> ApiResponse {
            executeResponse
        }

        func upload(request: URLRequest, fileUrl _: URL, timeout: TimeInterval, progress _: Progress?) async throws -> ApiResponse {
            timeouts.append(timeout)
            uploadedRequest = request; return uploadResponse
        }

        func multiPartUpload(
            request: URLRequest,
            body _: MultipartBody,
            timeout: TimeInterval,
            progress _: Progress?
        ) async throws -> ApiResponse {
            timeouts.append(timeout)
            multipartRequest = request; return multipartResponse
        }

        func download(url _: URL, in _: URL, progress _: Progress?) async throws -> URL {
            throw ApiError.invalidURL
        }

        func cancelAll() {}
        func invalidate() {}
    }

    @Suite(.serialized) struct RestClientTests {
        private func configuration() -> URLSessionConfiguration {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [MockingURLProtocol.self]
            return configuration
        }

        private func client(
            baseURL: URL? = URL(string: "https://rest-client.example.com"), apiKey: String? = "test-api-key",
            headers: [String: String] = [:], service: any NetworkServiceProtocol? = nil,
            errorSubject: PassthroughSubject<ApiError, Never> = .init()
        ) -> RestClient {
            RestClient(
                baseURLProvider: RESTBaseURLProvider(baseURL: baseURL), apiKeyProvider: RESTApiKeyProvider(apiKey: apiKey),
                service: service ?? NetworkService(configuration: configuration()),
                headerProvider: headers.isEmpty ? nil : RESTHeaderProvider(headers: headers), errorSubject: errorSubject
            )
        }

        @Test func `creates requests and adds headers`() throws {
            let request = try client(headers: ["X-Test": "value"]).createRequest(RESTRequest(path: "users"))
            #expect(request.url?.absoluteString == "https://rest-client.example.com/users")
            #expect(request.value(forHTTPHeaderField: "X-Test") == "value")
            #expect(throws: ApiError.self) { _ = try client(baseURL: nil).createRequest(RESTRequest(path: "users")) }
        }

        @Test func `request headers override default headers`() throws {
            let restClient = client(headers: ["accept": "application/json", "X-Test": "default"])
            let url = try #require(URL(string: "https://rest-client.example.com/users"))
            var custom = URLRequest(url: url)
            custom.setValue("text/csv", forHTTPHeaderField: "Accept")
            custom.setValue("request", forHTTPHeaderField: "x-test")

            let overriding = try restClient.createRequest(custom)
            #expect(overriding.value(forHTTPHeaderField: "Accept") == "text/csv")
            #expect(overriding.value(forHTTPHeaderField: "X-Test") == "request")

            // The builder's own `Accept: */*` does not hide the default.
            let built = try restClient.createRequest(#require(URLRequestBuilder(url: url)))
            #expect(built.value(forHTTPHeaderField: "Accept") == "application/json")
            #expect(built.value(forHTTPHeaderField: "X-Test") == "default")
        }

        @Test(arguments: [
            ("https://rest-client.example.com/users", true),
            ("HTTPS://REST-CLIENT.example.com:443/users", true),
            ("wss://rest-client.example.com/socket", true),
            ("https://other.example.com/users", false),
            ("https://rest-client.example.com.evil.example/users", false),
            ("https://rest-client.example.com:8443/users", false),
            ("http://rest-client.example.com/users", false),
            ("ws://rest-client.example.com/socket", false)
        ])
        func `default headers stay with the origin of the base URL`(address: String, isSameOrigin: Bool) throws {
            let restClient = client(headers: ["X-API-Key": "secret", "Authorization": "Bearer token", "Accept-Language": "fr"])
            var custom = try URLRequest(url: #require(URL(string: address)))
            custom.setValue("request", forHTTPHeaderField: "X-Request")

            let request = try restClient.createRequest(custom)

            #expect(request.value(forHTTPHeaderField: "X-API-Key") == (isSameOrigin ? "secret" : nil))
            #expect(request.value(forHTTPHeaderField: "Authorization") == (isSameOrigin ? "Bearer token" : nil))
            #expect(request.value(forHTTPHeaderField: "Accept-Language") == "fr")
            #expect(request.value(forHTTPHeaderField: "X-Request") == "request")
        }

        @Test(arguments: [(nil, 3600), (60, 3600), (90, 90), (7200, 7200)] as [(TimeInterval?, TimeInterval)])
        func `uploads have an hour unless the request sets a timeout`(requested: TimeInterval?, expected: TimeInterval) async throws {
            let stub = RESTStubNetworkService()
            let restClient = client(service: stub)
            var request = try URLRequest(url: #require(URL(string: "https://rest-client.example.com/upload")))
            if let requested {
                request.timeoutInterval = requested
            }
            let body = try #require(try MultipartBody.Builder()).addBinaryPart("name", data: Data("value".utf8)).build()

            let _: ApiResponse = try await restClient.upload(request: request, fileUrl: URL(fileURLWithPath: "/unused"))
            let _: ApiResponse = try await restClient.postMultipart(request: RESTTimedMultipartRequest(request: request, body: body))

            #expect(stub.timeouts == [expected, expected])
        }

        @Test func `executes raw and decodable responses`() async throws {
            let url = try #require(URL(string: "https://rest-client.example.com/users"))
            let data = Data(#"{"id":1,"name":"John"}"#.utf8)
            Mock(url: url, contentType: .json, statusCode: 200, data: [.get: data]).register()
            let restClient = client()
            let raw = try await restClient.execute(request: RESTRequest(path: "users"))
            #expect(raw.statusCode == 200)
            let result: ApiOperationResult<RESTResponse> = try await restClient.execute(request: RESTRequest(path: "users"))
            #expect(result.value == RESTResponse(id: 1, name: "John"))
        }

        @Test func `maps invalid status and decode failures to API errors`() async throws {
            let url = try #require(URL(string: "https://rest-client.example.com/users"))
            let restClient = client()
            Mock(url: url, contentType: .json, statusCode: 404, data: [.get: Data()]).register()
            await #expect(throws: ApiError.self) { let _: ApiOperationResult<RESTResponse> = try await restClient.execute(request: RESTRequest(path: "users")) }
            Mock(url: url, contentType: .json, statusCode: 200, data: [.get: Data(#"{"invalid":true}"#.utf8)]).register()
            await #expect(throws: ApiError.self) { let _: ApiOperationResult<RESTResponse> = try await restClient.execute(request: RESTRequest(path: "users")) }
        }

        @Test func `invalid status preserves response for execute upload and multipart`() async throws {
            let body = Data("error body".utf8)
            let headers: [String: any Sendable] = ["X-Request-ID": "request-123"]
            let response = ApiResponse(status: 422, data: body, headers: headers)
            let service = RESTStubNetworkService()
            service.executeResponse = response
            service.uploadResponse = response
            service.multipartResponse = response
            let restClient = client(service: service)

            do {
                _ = try await restClient.execute(request: RESTRequest(path: "users"), validStatusCode: [200])
                Issue.record("Execute should have thrown")
            } catch let error as ApiError {
                assertInvalidStatus(error, response: response)
            }

            let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("roundtrip-invalid-status-upload-\(UUID()).txt")
            try Data("upload".utf8).write(to: fileURL)
            defer { try? FileManager.default.removeItem(at: fileURL) }

            do {
                let _: ApiOperationResult<RESTResponse> = try await restClient.upload(
                    request: RESTRequest(path: "upload", method: "POST"),
                    fileUrl: fileURL,
                    validStatusCode: [200]
                )
                Issue.record("Upload should have thrown")
            } catch let error as ApiError {
                assertInvalidStatus(error, response: response)
            }

            let optionalBuilder = try MultipartBody.Builder()
            let builder = try #require(optionalBuilder)
            builder.addPart(name: "field", part: .init(name: "field", text: "value"))
            let multipartBody = try builder.build()
            defer { multipartBody.cleanup() }

            do {
                let _: ApiOperationResult<RESTResponse> = try await restClient.postMultipart(
                    request: RESTMultipartRequest(body: multipartBody, error: nil),
                    validStatusCode: [200]
                )
                Issue.record("Multipart upload should have thrown")
            } catch let error as ApiError {
                assertInvalidStatus(error, response: response)
            }
        }

        private func assertInvalidStatus(_ error: ApiError, response: ApiResponse, sourceLocation: SourceLocation = #_sourceLocation) {
            guard case let .invalidStatusCode(statusCode, actualResponse) = error else {
                Issue.record("Expected invalid status code error", sourceLocation: sourceLocation)
                return
            }
            #expect(statusCode == response.statusCode, sourceLocation: sourceLocation)
            #expect(actualResponse?.statusCode == response.statusCode, sourceLocation: sourceLocation)
            #expect(actualResponse?.data == response.data, sourceLocation: sourceLocation)
            #expect(actualResponse?.headers["X-Request-ID"] as? String == "request-123", sourceLocation: sourceLocation)
        }

        @Test func `exposes and requires API key`() async throws {
            let restClient = client(apiKey: "key")
            let apiKey = await restClient.apiKey()
            #expect(apiKey == "key")
            let requiredKey = try await restClient.requireApiKey()
            #expect(requiredKey == "key")
            await #expect(throws: ApiError.self) { _ = try await client(apiKey: nil).requireApiKey() }
        }

        @Test func `forwards api errors to subject`() async throws {
            let url = try #require(URL(string: "https://rest-client.example.com/users"))
            Mock(url: url, contentType: .json, statusCode: 500, data: [.get: Data()]).register()
            let subject = PassthroughSubject<ApiError, Never>()
            var received = false
            let cancellable = subject.sink { _ in received = true }
            defer { cancellable.cancel() }
            await #expect(throws: ApiError.self) { _ = try await client(errorSubject: subject).execute(request: RESTRequest(path: "users")) }
            #expect(received)
        }

        @Test func `forwards decoding failures to subject once`() async throws {
            let service = RESTStubNetworkService()
            let invalid = Data(#"{"invalid":true}"#.utf8)
            service.executeResponse = ApiResponse(status: 200, data: invalid)
            service.uploadResponse = ApiResponse(status: 201, data: invalid)
            service.multipartResponse = ApiResponse(status: 201, data: invalid)
            let subject = PassthroughSubject<ApiError, Never>()
            var decodingFailures = 0
            let cancellable = subject.sink { error in
                if case .responseDecodingFailed = error {
                    decodingFailures += 1
                }
            }
            defer { cancellable.cancel() }
            let restClient = client(service: service, errorSubject: subject)
            let builder = try #require(try MultipartBody.Builder())
            let body = try builder.build()
            defer { body.cleanup() }

            await #expect(throws: ApiError.self) {
                let _: ApiOperationResult<RESTResponse> = try await restClient.execute(request: RESTRequest(path: "users"))
            }
            #expect(decodingFailures == 1)
            await #expect(throws: ApiError.self) {
                let _: ApiOperationResult<RESTResponse> = try await restClient.upload(request: RESTRequest(path: "upload"), fileUrl: body.url)
            }
            #expect(decodingFailures == 2)
            await #expect(throws: ApiError.self) {
                let _: ApiOperationResult<RESTResponse> = try await restClient.postMultipart(request: RESTMultipartRequest(body: body, error: nil))
            }
            #expect(decodingFailures == 3)
        }

        @Test func `forwards upload transport failures to subject`() async throws {
            let subject = PassthroughSubject<ApiError, Never>()
            var received: [ApiError] = []
            let cancellable = subject.sink { received.append($0) }
            defer { cancellable.cancel() }
            let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("roundtrip-failed-upload-\(UUID()).txt")
            try Data("upload".utf8).write(to: fileURL)
            defer { try? FileManager.default.removeItem(at: fileURL) }
            // Nothing listens on this port.
            let restClient = client(
                baseURL: URL(string: "http://127.0.0.1:1"),
                service: NetworkService(configuration: .ephemeral),
                errorSubject: subject
            )

            await #expect(throws: ApiError.self) {
                let _: ApiOperationResult<RESTResponse> = try await restClient.upload(
                    request: RESTRequest(path: "upload", method: "POST"),
                    fileUrl: fileURL
                )
            }
            guard case .networkUnreachable? = received.first, received.count == 1 else {
                Issue.record("Expected one networkUnreachable error, got \(received)")
                return
            }
        }

        @Test func `cleans multipart body when request construction fails`() async throws {
            let builder = try #require(try MultipartBody.Builder())
            builder.addPart(name: "field", part: .init(name: "field", text: "value"))
            let body = try builder.build()
            defer { body.cleanup() }
            let service = RESTStubNetworkService()

            await #expect(throws: ApiError.self) {
                let _: ApiResponse = try await client(baseURL: nil, service: service).postMultipart(
                    request: RESTMultipartRequest(body: body, error: nil)
                )
            }

            #expect(service.multipartRequest == nil)
            #expect(!FileManager.default.fileExists(atPath: body.url.path))
        }

        @Test func `uploads and posts multipart bodies with stub service`() async throws {
            let service = RESTStubNetworkService()
            service.uploadResponse = ApiResponse(status: 201, data: Data(#"{"id":7,"name":"Upload"}"#.utf8))
            let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("roundtrip-client-upload-\(UUID()).txt")
            try Data("test".utf8).write(to: fileURL)
            defer { try? FileManager.default.removeItem(at: fileURL) }
            let restClient = client(service: service)
            let upload: ApiOperationResult<RESTResponse> = try await restClient.upload(request: RESTRequest(path: "upload", method: "POST"), fileUrl: fileURL)
            #expect(upload.value == RESTResponse(id: 7, name: "Upload"))
            #expect(service.uploadedRequest?.httpMethod == "POST")

            let optionalBuilder = try MultipartBody.Builder()
            let builder = try #require(optionalBuilder)
            builder.addPart(name: "field", part: .init(name: "field", text: "value"))
            let body = try builder.build()
            defer { body.cleanup() }
            service.multipartResponse = ApiResponse(status: 201, data: Data(#"{"id":8,"name":"Multipart"}"#.utf8))
            let multipart: ApiOperationResult<RESTResponse> = try await restClient.postMultipart(request: RESTMultipartRequest(body: body, error: nil))
            #expect(multipart.value == RESTResponse(id: 8, name: "Multipart"))
            #expect(service.multipartRequest?.value(forHTTPHeaderField: "Content-Type")?.contains("multipart/form-data") == true)
        }
    }
#endif
