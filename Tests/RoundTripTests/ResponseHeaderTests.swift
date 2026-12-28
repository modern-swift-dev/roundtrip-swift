import Foundation
import RoundTrip
import Testing
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

struct ResponseHeaderTests {
    @Test(arguments: [
        ("ETag", "\"1\""),
        ("WWW-Authenticate", "Bearer"),
        ("content-language", "fr")
    ])
    func `finds a header in any case`(name: String, value: String) throws {
        let response = try ApiResponse(data: nil, response: httpResponse(headers: [name: value]))

        for spelling in [name, name.lowercased(), name.uppercased()] {
            #expect(response.header(spelling) == value)
        }
        #expect(response.header("X-Missing") == nil)
    }

    @Test func `gives a header of a test response as text`() {
        let response = ApiResponse(status: 200, headers: ["Retry-After": 30, "Date": Date(timeIntervalSince1970: 0)])

        #expect(response.header("retry-after") == "30")
        #expect(response.header("date") == "Thu, 01 Jan 1970 00:00:00 GMT")
    }

    @Test(arguments: [
        ("Sun, 06 Nov 1994 08:49:37 GMT", 784_111_777.0),
        ("Sunday, 06-Nov-94 08:49:37 GMT", 784_111_777.0),
        ("Sun Nov  6 08:49:37 1994", 784_111_777.0),
        ("Wed Nov 16 08:49:37 1994", 784_975_777.0),
        ("Thursday, 06-Nov-25 08:49:37 GMT", 1_762_418_977.0)
    ])
    func `reads the date formats of RFC 9110`(text: String, interval: Double) throws {
        let response = try httpResponse(headers: ["last-modified": text, "EXPIRES": text])

        #expect(response.lastModified == Date(timeIntervalSince1970: interval))
        #expect(response.expires == Date(timeIntervalSince1970: interval))
    }

    @Test(arguments: ["0", "-1", "Sun, 06 Nov 1994", "1994-11-06T08:49:37Z"])
    func `reads no date from other text`(text: String) throws {
        let response = try httpResponse(headers: ["Expires": text])

        #expect(response.expires == nil)
        #expect(response.lastModified == nil)
    }

    @Test func `describes a response without its headers and body`() throws {
        let response = try ApiResponse(
            data: Data("secret-body".utf8),
            response: httpResponse(status: 401, headers: ["Set-Cookie": "session=secret-cookie", "Content-Type": "application/json"])
        )
        let error = ApiError.invalidStatusCode(401, response)
        let result = ApiOperationResult(response: response, value: 1)

        for description in [String(describing: response), String(reflecting: response)] {
            #expect(description == "ApiResponse(status: 401, mimeType: application/json, bytes: 11)")
        }
        for description in [String(describing: error), String(reflecting: error), "\(result)"] {
            #expect(description.contains("ApiResponse(status: 401, mimeType: application/json, bytes: 11)"))
            #expect(!description.contains("secret"))
            #expect(!description.contains("Set-Cookie"))
        }
    }

    @Test func `describes the size of a downloaded file`() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("description-\(UUID()).bin")
        try Data(repeating: 65, count: 42).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let response = try ApiResponse(file: file, response: httpResponse(headers: ["Content-Type": "image/png"]))

        #expect(String(describing: response) == "ApiResponse(status: 200, mimeType: image/png, bytes: 42)")
        #expect(String(describing: ApiResponse(status: 204)) == "ApiResponse(status: 204, mimeType: nil, bytes: 0)")
    }

    private func httpResponse(status: Int = 200, headers: [String: String]) throws -> HTTPURLResponse {
        let url = try #require(URL(string: "https://example.com"))
        return try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers))
    }
}
