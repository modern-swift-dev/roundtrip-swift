import Foundation
import RoundTrip
import Testing
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@Suite(.serialized) struct URLRequestExtTests {

    @Test func `add header with name`() throws {
        var request = URLRequest(url: try testURL())
        request.add(header: "value", named: "X-Custom-Header")
        #expect(request.value(forHTTPHeaderField: "X-Custom-Header") == "value")
    }

    @Test func `add multiple headers`() throws {
        var request = URLRequest(url: try testURL())
        request.add(header: "value1", named: "Header1")
        request.add(header: "value2", named: "Header2")
        #expect(request.value(forHTTPHeaderField: "Header1") == "value1")
        #expect(request.value(forHTTPHeaderField: "Header2") == "value2")
    }

    @Test func `add header overwrites previous`() throws {
        var request = URLRequest(url: try testURL())
        request.add(header: "first", named: "X-Header")
        request.add(header: "second", named: "X-Header")
        #expect(request.value(forHTTPHeaderField: "X-Header") == "second")
    }

    private func testURL() throws -> URL {
        try #require(URL(string: "https://example.com"))
    }
}
