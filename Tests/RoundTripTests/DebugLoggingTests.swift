import Foundation
@testable import RoundTrip
import Testing
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

struct DebugLoggingTests {
    @Test func `debug message is only built when logging is enabled`() {
        var messageBuildCount = 0
        func makeMessage() -> String {
            messageBuildCount += 1
            return "RoundTrip debug logging evaluation test"
        }

        let isEnabled = RoundTripSupport.isDebugLoggingEnabled
        RoundTripSupport.logDebug(makeMessage())

        #expect(messageBuildCount == (isEnabled ? 1 : 0))
    }

    @Test func `error summary holds no request details`() throws {
        let url = try #require(URL(string: "https://example.com/users?token=secret"))
        let error = URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: url])
        let response = ApiResponse(status: 500, data: Data("secret".utf8), headers: ["Set-Cookie": "secret"])

        #expect(RoundTripSupport.logSummary(of: error) == "NSURLErrorDomain -1001")
        #expect(RoundTripSupport.logSummary(of: ApiError.unknown(error)) == "NSURLErrorDomain -1001")
        #expect(RoundTripSupport.logSummary(of: ApiError.responseDecodingFailed(Data("secret".utf8), error)) == "NSURLErrorDomain -1001")
        #expect(!RoundTripSupport.logSummary(of: ApiError.invalidStatusCode(500, response)).contains("secret"))
    }
}
