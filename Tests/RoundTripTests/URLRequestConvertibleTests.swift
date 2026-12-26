import Foundation
import RoundTrip
import Testing
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@Suite(.serialized) struct URLRequestConvertibleTests {
    private static let testURL = URL(string: "https://api.example.com/test") ?? URL(fileURLWithPath: "/")
    private static let otherURL = URL(string: "https://other.com") ?? URL(fileURLWithPath: "/")

    // MARK: - URL Conformance Tests

    @Test func `url build request`() throws {
        let request = try Self.testURL.buildRequest(baseUrl: nil, encoder: JSONEncoder())
        #expect(request.url == Self.testURL)
    }

    @Test func `url build request ignores base URL`() throws {
        let request = try Self.testURL.buildRequest(baseUrl: Self.otherURL, encoder: JSONEncoder())
        #expect(request.url == Self.testURL)
    }

    // MARK: - URLRequest Conformance Tests

    @Test func `url request build request`() throws {
        let originalRequest = URLRequest(url: Self.testURL)
        let request = try originalRequest.buildRequest(baseUrl: nil, encoder: JSONEncoder())
        #expect(request.url == originalRequest.url)
    }

    @Test func `url request build request preserves method`() throws {
        var originalRequest = URLRequest(url: Self.testURL)
        originalRequest.httpMethod = "POST"
        let request = try originalRequest.buildRequest(baseUrl: nil, encoder: JSONEncoder())
        #expect(request.httpMethod == "POST")
    }

    @Test func `url request build request preserves headers`() throws {
        var originalRequest = URLRequest(url: Self.testURL)
        originalRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let request = try originalRequest.buildRequest(baseUrl: nil, encoder: JSONEncoder())
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }
}
