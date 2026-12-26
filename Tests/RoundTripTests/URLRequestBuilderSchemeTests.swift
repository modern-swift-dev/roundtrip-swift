import Foundation
import RoundTrip
import Testing
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@Suite(.serialized) struct URLRequestBuilderSchemeTests {

    @Test func `scheme HTTPS`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setScheme(.https)
        let request = try #require(builder.build())
        #expect(request.url?.scheme == "https")
    }

    @Test func `scheme file`() throws {
        let builder = URLRequestBuilder()
            .setHost("localhost")
            .setScheme(.file)
        let request = try #require(builder.build())
        #expect(request.url?.scheme == "file")
    }

    @Test func `scheme web socket`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setScheme(.webSocket)
        let request = try #require(builder.build())
        #expect(request.url?.scheme == "ws")
    }

    @Test func `scheme secure web socket`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setScheme(.secureWebSocket)
        let request = try #require(builder.build())
        #expect(request.url?.scheme == "wss")
    }
}
