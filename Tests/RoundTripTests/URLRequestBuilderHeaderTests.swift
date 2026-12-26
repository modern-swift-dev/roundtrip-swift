import Foundation
import RoundTrip
import Testing
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@Suite(.serialized) struct URLRequestBuilderHeaderTests {

    // MARK: - Custom Header Tests

    @Test func `add custom header`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .addHeader("X-Custom-Header", value: "custom-value")
        let request = try #require(builder.build())
        #expect(request.value(forHTTPHeaderField: "X-Custom-Header") == "custom-value")
    }

    // MARK: - Authorization Tests

    @Test func `add authorization header`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .addHeader(.authorization("Bearer token123"))
        let request = try #require(builder.build())
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token123")
    }

    // MARK: - Accept Headers Tests

    @Test func `add accept header`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .addHeader(.accept(.json))
        let request = try #require(builder.build())
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
    }

    @Test func `add accept raw header`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .addHeader(.acceptRaw("custom/type"))
        let request = try #require(builder.build())
        #expect(request.value(forHTTPHeaderField: "Accept") == "custom/type")
    }

    @Test func `add accept encoding header`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .addHeader(.acceptEncoding("gzip, deflate"))
        let request = try #require(builder.build())
        #expect(request.value(forHTTPHeaderField: "Accept-Encoding") == "gzip, deflate")
    }

    @Test func `add accept charset header`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .addHeader(.acceptCharset("utf-8"))
        let request = try #require(builder.build())
        #expect(request.value(forHTTPHeaderField: "Accept-Charset") == "utf-8")
    }

    @Test func `add accept language header`() throws {
        let locale = Locale(identifier: "en_US")
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .addHeader(.acceptLanguage(locale))
        let request = try #require(builder.build())
        #expect(request.value(forHTTPHeaderField: "Accept-Language") == "en-US")
    }

    @Test func `add accept language header without region`() throws {
        let locale = Locale(identifier: "fr")
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .addHeader(.acceptLanguage(locale))
        let request = try #require(builder.build())
        #expect(request.value(forHTTPHeaderField: "Accept-Language") == "fr")
    }

    @Test func `add accept language raw header`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .addHeader(.acceptLanguageRaw("en-GB"))
        let request = try #require(builder.build())
        #expect(request.value(forHTTPHeaderField: "Accept-Language") == "en-GB")
    }

    // MARK: - Content-Type Headers Tests

    @Test func `add content type header`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .addHeader(.contentType(.json))
        let request = try #require(builder.build())
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test func `add content type raw header`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .addHeader(.contentTypeRaw("custom/type"))
        let request = try #require(builder.build())
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "custom/type")
    }

    @Test func `add content length header`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .addHeader(.contentLength(1024))
        let request = try #require(builder.build())
        #expect(request.value(forHTTPHeaderField: "Content-Length") == "1024")
    }

    // MARK: - Conditional Headers Tests

    @Test func `add if modified since header`() throws {
        let date = Date(timeIntervalSince1970: 0)
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .addHeader(.ifModifiedSince(date))
        let request = try #require(builder.build())
        #expect(request.value(forHTTPHeaderField: "If-Modified-Since") == "Thu, 01 Jan 1970 00:00:00 GMT")
    }

    @Test func `add if unmodified since header`() throws {
        let date = Date(timeIntervalSince1970: 0)
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .addHeader(.ifUnmodifiedSince(date))
        let request = try #require(builder.build())
        #expect(request.value(forHTTPHeaderField: "If-Unmodified-Since") == "Thu, 01 Jan 1970 00:00:00 GMT")
    }

    @Test func `add if match header`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .addHeader(.ifMatch("etag-value"))
        let request = try #require(builder.build())
        #expect(request.value(forHTTPHeaderField: "If-Match") == "etag-value")
    }

    @Test func `add if none match header`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .addHeader(.ifNoneMatch("etag-value"))
        let request = try #require(builder.build())
        #expect(request.value(forHTTPHeaderField: "If-None-Match") == "etag-value")
    }

    // MARK: - DNT Header Tests

    @Test func `add do not track header true`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .addHeader(.doNotTrack(true))
        let request = try #require(builder.build())
        #expect(request.value(forHTTPHeaderField: "DNT") == "1")
    }

    @Test func `add do not track header false`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .addHeader(.doNotTrack(false))
        let request = try #require(builder.build())
        #expect(request.value(forHTTPHeaderField: "DNT") == "0")
    }

}
