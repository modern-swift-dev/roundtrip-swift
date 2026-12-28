import Foundation
import RoundTrip
import Testing
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

struct URLRequestBuilderFidelityTests {
    @Test(arguments: ["GET", "HEAD", "OPTIONS", "TRACE", "CONNECT"])
    func `leaves out the body and its headers for a method without a body`(name: String) throws {
        let method = try #require(URLRequestBuilder.Method(rawValue: name))
        let request = try #require(try URLRequestBuilder()
            .setHost("example.com")
            .setMethod(method)
            .addHeader("X-Trace", value: "1")
            .setBody(["name": "Ada"])
            .addHeader("content-type", value: "text/plain")
            .build())

        #expect(request.httpBody == nil)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == nil)
        #expect(request.value(forHTTPHeaderField: "Content-Length") == nil)
        #expect(request.value(forHTTPHeaderField: "X-Trace") == "1")
    }

    @Test func `keeps the body headers when the method changes to one with a body`() throws {
        let builder = URLRequestBuilder()
            .setHost("example.com")
            .setBody(Data("abc".utf8))
        _ = builder.build()
        let request = try #require(builder.setMethod(.post).build())

        #expect(request.value(forHTTPHeaderField: "Content-Length") == "3")
    }

    @Test func `keeps the headers of a request without a body`() throws {
        let request = try #require(URLRequestBuilder()
            .setHost("example.com")
            .addHeader(.contentType(.json))
            .build())

        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test(arguments: ["GET", "POST"])
    func `keeps the headers of a file backed multipart body`(name: String) throws {
        let method = try #require(URLRequestBuilder.Method(rawValue: name))
        let multipart = try #require(try MultipartBody.Builder())
        multipart.addPart(name: "field", part: .init(name: "field", text: "value"))
        let body = try multipart.build()
        defer { body.cleanup() }

        let request = try #require(try URLRequestBuilder()
            .setHost("example.com")
            .setMethod(method)
            .setBody(body)
            .build())

        #expect(request.value(forHTTPHeaderField: "Content-Type") == body.contentType)
        #expect(request.value(forHTTPHeaderField: "Content-Length") == body.size.map(String.init))
    }

    @Test func `replaces a header whose name differs only in case`() throws {
        let request = try #require(URLRequestBuilder()
            .setHost("example.com")
            .addHeader("accept", value: "text/csv")
            .addHeader("x-id", value: "1")
            .addHeader("X-ID", value: "2")
            .addHeader("CONTENT-TYPE", value: "text/plain")
            .addHeader(.contentType(.json))
            .build())

        let headers = try #require(request.allHTTPHeaderFields)
        #expect(headers.count == 3)
        #expect(request.value(forHTTPHeaderField: "Accept") == "text/csv")
        #expect(request.value(forHTTPHeaderField: "X-Id") == "2")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test(arguments: [
        ("zh-Hans-HK", "zh-Hans-HK"),
        ("zh-Hant-TW", "zh-Hant-TW"),
        ("sr-Latn", "sr-Latn"),
        ("fr", "fr"),
        ("en_US_POSIX", "en-US"),
        ("en_US@calendar=buddhist;currency=EUR", "en-US"),
        ("ca_ES_VALENCIA", "ca-ES-valencia"),
        ("", "en")
    ])
    func `sends the BCP 47 identifier of a locale without its Unicode extension`(identifier: String, header: String) throws {
        let request = try #require(URLRequestBuilder()
            .setHost("example.com")
            .addHeader(.acceptLanguage(Locale(identifier: identifier)))
            .build())

        #expect(request.value(forHTTPHeaderField: "Accept-Language") == header)
    }

    @Test func `sends an empty form as an empty body`() throws {
        let request = try #require(try URLRequestBuilder()
            .setHost("example.com")
            .setMethod(.post)
            .setBody(["name": "Ada"])
            .setBody(formEncoded: [])
            .build())

        #expect(request.httpBody == Data())
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        #expect(request.value(forHTTPHeaderField: "Content-Length") == "0")
    }
}
