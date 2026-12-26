import Foundation
import RoundTrip
import Testing
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@Suite(.serialized) struct URLRequestBuilderTests {

    // MARK: - Initialization Tests

    @Test func `init default`() throws {
        let builder = URLRequestBuilder()
        let request = try #require(builder.build())
        #expect(request.url?.scheme == "https")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Accept") == "*/*")
    }

    @Test func `init with string`() throws {
        let builder = try #require(URLRequestBuilder(string: "https://api.example.com/v1/users"))
        let request = try #require(builder.build())
        #expect(request.url?.scheme == "https")
        #expect(request.url?.host == "api.example.com")
        #expect(request.url?.path == "/v1/users")
    }

    @Test func `init with invalid string`() {
        let builder = URLRequestBuilder(string: "not a valid url ://")
        #expect(builder == nil)
    }

    @Test func `init with URL`() throws {
        let url = try #require(URL(string: "https://api.example.com/v1/users"))
        let builder = try #require(URLRequestBuilder(url: url))
        let request = try #require(builder.build())
        #expect(request.url?.host == "api.example.com")
    }

    @Test func `init with file URL returns nil`() {
        let fileURL = URL(fileURLWithPath: "/tmp/test.txt")
        let builder = URLRequestBuilder(url: fileURL)
        #expect(builder == nil)
    }

    @Test func `init with base URL and path`() throws {
        let baseURL = try #require(URL(string: "https://api.example.com"))
        let builder = try #require(URLRequestBuilder(baseURL: baseURL, path: "v1/users"))
        let request = try #require(builder.build())
        #expect(request.url?.path == "/v1/users")
    }

    @Test func `init with base URL file URL returns nil`() {
        let fileURL = URL(fileURLWithPath: "/tmp")
        let builder = URLRequestBuilder(baseURL: fileURL, path: "test")
        #expect(builder == nil)
    }

    // MARK: - Host and Port Tests

    @Test func `set host`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
        let request = try #require(builder.build())
        #expect(request.url?.host == "api.example.com")
    }

    @Test func `set host empty does nothing`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setHost("")
        let request = try #require(builder.build())
        #expect(request.url?.host == "api.example.com")
    }

    @Test func `set port`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setPort(8080)
        let request = try #require(builder.build())
        #expect(request.url?.port == 8080)
    }

    // MARK: - Path Tests

    @Test func `set path`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setPath("v1/users")
        let request = try #require(builder.build())
        #expect(request.url?.path == "/v1/users")
    }

    @Test func `set path normalizes slashes`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setPath("/v1//users")
        let request = try #require(builder.build())
        #expect(request.url?.path == "/v1/users")
    }

    @Test func `set path empty does nothing`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setPath("initial")
            .setPath("")
        let request = try #require(builder.build())
        #expect(request.url?.path == "/initial")
    }

    @Test func `append path`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setPath("v1")
            .appendPath("users")
            .appendPath("123")
        let request = try #require(builder.build())
        #expect(request.url?.path == "/v1/users/123")
    }

    @Test func `append path empty does nothing`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setPath("v1")
            .appendPath("")
        let request = try #require(builder.build())
        #expect(request.url?.path == "/v1")
    }

    // MARK: - Fragment Tests

    @Test func `set fragment`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setFragment("section1")
        let request = try #require(builder.build())
        #expect(request.url?.fragment == "section1")
    }

    @Test func `set fragment empty does nothing`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setFragment("section1")
            .setFragment("")
        let request = try #require(builder.build())
        #expect(request.url?.fragment == "section1")
    }

    // MARK: - Service Type Tests

    @Test func `set service type`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setServiceType(.video)
        let request = try #require(builder.build())
        #expect(request.networkServiceType == .video)
    }

    // MARK: - URLRequestConvertible Tests

    @Test func `build request success`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
        let request = try builder.buildRequest(baseUrl: nil, encoder: .init())
        #expect(request.url?.host == "api.example.com")
    }

    @Test func `cache policy is explicit in every build configuration`() throws {
        let url = try #require(URL(string: "https://example.com"))
        let builder = try #require(URLRequestBuilder(url: url))

        #expect(builder.build()?.cachePolicy == .useProtocolCachePolicy)
        #expect(builder.setCachePolicy(.reloadIgnoringLocalCacheData).build()?.cachePolicy == .reloadIgnoringLocalCacheData)
    }
}
