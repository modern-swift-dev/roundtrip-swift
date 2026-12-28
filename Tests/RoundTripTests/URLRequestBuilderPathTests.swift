import Foundation
import RoundTrip
import Testing
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

struct URLRequestBuilderPathTests {
    @Test(arguments: [
        ("https://example.com/v1", "users"),
        ("https://example.com/v1/", "users"),
        ("https://example.com/v1", "/users"),
        ("https://example.com/v1/", "/users"),
        ("https://example.com/v1//", "//users")
    ])
    func `joins the base URL and the path with one slash`(base: String, path: String) throws {
        let url = try #require(URL(string: base))
        let fromBaseURL = try #require(URLRequestBuilder(baseURL: url, path: path)?.build())
        let appended = try #require(URLRequestBuilder(string: base)?.appendPath(path).build())

        #expect(fromBaseURL.url?.absoluteString == "https://example.com/v1/users")
        #expect(appended.url?.absoluteString == "https://example.com/v1/users")
    }

    @Test(arguments: ["x", "/x", "//x", "///x"])
    func `sets a path that starts with one slash`(path: String) throws {
        let request = try #require(URLRequestBuilder().setHost("example.com").setPath(path).build())

        #expect(request.url?.absoluteString == "https://example.com/x")
    }

    @Test func `keeps a trailing slash of the path`() throws {
        let request = try #require(URLRequestBuilder(string: "https://example.com/v1")?.appendPath("/").build())

        #expect(request.url?.absoluteString == "https://example.com/v1/")
    }

    @Test(arguments: [
        "https://example.com/projects/group%2Fname",
        "https://example.com/a%2Bb%3Bc",
        "https://example.com/a;b=1/100%25",
        "https://example.com/caf%C3%A9/a%20b"
    ])
    func `keeps the escapes of the URL when a path is appended`(base: String) throws {
        let url = try #require(URL(string: base))
        let appended = try #require(URLRequestBuilder(url: url)?.appendPath("issues").build())
        let fromBaseURL = try #require(URLRequestBuilder(baseURL: url, path: "issues")?.build())

        #expect(appended.url?.absoluteString == "\(base)/issues")
        #expect(fromBaseURL.url?.absoluteString == "\(base)/issues")
    }

    @Test func `treats a path argument as plain text`() throws {
        let request = try #require(URLRequestBuilder(string: "https://example.com/v1")?.appendPath("a%2F b?c=1#d").build())

        #expect(request.url?.absoluteString == "https://example.com/v1/a%252F%20b%3Fc=1%23d")
        #expect(request.url?.query == nil)
    }
}
