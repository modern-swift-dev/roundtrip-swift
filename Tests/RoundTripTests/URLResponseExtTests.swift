import Foundation
import RoundTrip
import Testing
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@Suite(.serialized) struct URLResponseExtTests {

    // MARK: - Helper

    private func createHTTPURLResponse(statusCode: Int, headers: [String: String] = [:]) throws -> HTTPURLResponse {
        let testURL = try #require(URL(string: "https://example.com"))
        return try #require(HTTPURLResponse(
            url: testURL,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ))
    }

    private func createURLResponse() -> URLResponse {
        URLResponse(
            url: URL(fileURLWithPath: "/tmp/test"),
            mimeType: nil,
            expectedContentLength: 0,
            textEncodingName: nil
        )
    }

    // MARK: - Status Range Tests

    @Test func `is 2xx with 200`() throws {
        let response = try createHTTPURLResponse(statusCode: 200)
        #expect(response.is2xx == true)
    }

    @Test func `is 2xx with 299`() throws {
        let response = try createHTTPURLResponse(statusCode: 299)
        #expect(response.is2xx == true)
    }

    @Test func `is 2xx with 300 is false`() throws {
        let response = try createHTTPURLResponse(statusCode: 300)
        #expect(response.is2xx == false)
    }

    @Test func `is 2xx with non HTTP response`() {
        let response = createURLResponse()
        #expect(response.is2xx == false)
    }

    @Test func `is 3xx with 300`() throws {
        let response = try createHTTPURLResponse(statusCode: 300)
        #expect(response.is3xx == true)
    }

    @Test func `is 3xx with 399`() throws {
        let response = try createHTTPURLResponse(statusCode: 399)
        #expect(response.is3xx == true)
    }

    @Test func `is 3xx with 400 is false`() throws {
        let response = try createHTTPURLResponse(statusCode: 400)
        #expect(response.is3xx == false)
    }

    @Test func `is 3xx with non HTTP response`() {
        let response = createURLResponse()
        #expect(response.is3xx == false)
    }

    @Test func `is 4xx with 400`() throws {
        let response = try createHTTPURLResponse(statusCode: 400)
        #expect(response.is4xx == true)
    }

    @Test func `is 4xx with 499`() throws {
        let response = try createHTTPURLResponse(statusCode: 499)
        #expect(response.is4xx == true)
    }

    @Test func `is 4xx with 500 is false`() throws {
        let response = try createHTTPURLResponse(statusCode: 500)
        #expect(response.is4xx == false)
    }

    @Test func `is 4xx with non HTTP response`() {
        let response = createURLResponse()
        #expect(response.is4xx == false)
    }

    @Test func `is 5xx with 500`() throws {
        let response = try createHTTPURLResponse(statusCode: 500)
        #expect(response.is5xx == true)
    }

    @Test func `is 5xx with 599`() throws {
        let response = try createHTTPURLResponse(statusCode: 599)
        #expect(response.is5xx == true)
    }

    @Test func `is 5xx with 600 is false`() throws {
        let response = try createHTTPURLResponse(statusCode: 600)
        #expect(response.is5xx == false)
    }

    @Test func `is 5xx with non HTTP response`() {
        let response = createURLResponse()
        #expect(response.is5xx == false)
    }

    // MARK: - Specific Status Code Tests

    @Test func `is 200`() throws {
        let response = try createHTTPURLResponse(statusCode: 200)
        #expect(response.is200 == true)
    }

    @Test func `is 200 with 201 is false`() throws {
        let response = try createHTTPURLResponse(statusCode: 201)
        #expect(response.is200 == false)
    }

    @Test func `is 200 with non HTTP response`() {
        let response = createURLResponse()
        #expect(response.is200 == false)
    }

    @Test func `is 201`() throws {
        let response = try createHTTPURLResponse(statusCode: 201)
        #expect(response.is201 == true)
    }

    @Test func `is 201 with non HTTP response`() {
        let response = createURLResponse()
        #expect(response.is201 == false)
    }

    @Test func `is 302`() throws {
        let response = try createHTTPURLResponse(statusCode: 302)
        #expect(response.is302 == true)
    }

    @Test func `is 302 with non HTTP response`() {
        let response = createURLResponse()
        #expect(response.is302 == false)
    }

    @Test func `is 304`() throws {
        let response = try createHTTPURLResponse(statusCode: 304)
        #expect(response.is304 == true)
    }

    @Test func `is 304 with non HTTP response`() {
        let response = createURLResponse()
        #expect(response.is304 == false)
    }

    @Test func `is 400`() throws {
        let response = try createHTTPURLResponse(statusCode: 400)
        #expect(response.is400 == true)
    }

    @Test func `is 400 with non HTTP response`() {
        let response = createURLResponse()
        #expect(response.is400 == false)
    }

    @Test func `is 401`() throws {
        let response = try createHTTPURLResponse(statusCode: 401)
        #expect(response.is401 == true)
    }

    @Test func `is 401 with non HTTP response`() {
        let response = createURLResponse()
        #expect(response.is401 == false)
    }

    @Test func `is 403`() throws {
        let response = try createHTTPURLResponse(statusCode: 403)
        #expect(response.is403 == true)
    }

    @Test func `is 403 with non HTTP response`() {
        let response = createURLResponse()
        #expect(response.is403 == false)
    }

    @Test func `is 404`() throws {
        let response = try createHTTPURLResponse(statusCode: 404)
        #expect(response.is404 == true)
    }

    @Test func `is 404 with non HTTP response`() {
        let response = createURLResponse()
        #expect(response.is404 == false)
    }

    @Test func `is 500`() throws {
        let response = try createHTTPURLResponse(statusCode: 500)
        #expect(response.is500 == true)
    }

    @Test func `is 500 with non HTTP response`() {
        let response = createURLResponse()
        #expect(response.is500 == false)
    }

    @Test func `is 503`() throws {
        let response = try createHTTPURLResponse(statusCode: 503)
        #expect(response.is503 == true)
    }

    @Test func `is 503 with non HTTP response`() {
        let response = createURLResponse()
        #expect(response.is503 == false)
    }

    // MARK: - Header Parsing Tests

    @Test func `last modified with valid date`() throws {
        let response = try createHTTPURLResponse(
            statusCode: 200,
            headers: ["Last-Modified": "Thu, 01 Jan 1970 00:00:00 GMT"]
        )
        #expect(response.lastModified != nil)
        #expect(response.lastModified?.timeIntervalSince1970 == 0)
    }

    @Test func `last modified with invalid date`() throws {
        let response = try createHTTPURLResponse(
            statusCode: 200,
            headers: ["Last-Modified": "invalid-date"]
        )
        #expect(response.lastModified == nil)
    }

    @Test func `last modified with missing header`() throws {
        let response = try createHTTPURLResponse(statusCode: 200)
        #expect(response.lastModified == nil)
    }

    @Test func `last modified with non HTTP response`() {
        let response = createURLResponse()
        #expect(response.lastModified == nil)
    }

    @Test func `expires with valid date`() throws {
        let response = try createHTTPURLResponse(
            statusCode: 200,
            headers: ["Expires": "Thu, 01 Jan 1970 00:00:00 GMT"]
        )
        #expect(response.expires != nil)
        #expect(response.expires?.timeIntervalSince1970 == 0)
    }

    @Test func `expires with invalid date`() throws {
        let response = try createHTTPURLResponse(
            statusCode: 200,
            headers: ["Expires": "invalid-date"]
        )
        #expect(response.expires == nil)
    }

    @Test func `expires with missing header`() throws {
        let response = try createHTTPURLResponse(statusCode: 200)
        #expect(response.expires == nil)
    }

    @Test func `expires with non HTTP response`() {
        let response = createURLResponse()
        #expect(response.expires == nil)
    }

    @Test func `etag with valid value`() throws {
        let response = try createHTTPURLResponse(
            statusCode: 200,
            headers: ["ETag": "\"abc123\""]
        )
        #expect(response.etag == "\"abc123\"")
    }

    @Test func `etag with missing header`() throws {
        let response = try createHTTPURLResponse(statusCode: 200)
        #expect(response.etag == nil)
    }

    @Test func `etag with non HTTP response`() {
        let response = createURLResponse()
        #expect(response.etag == nil)
    }
}
