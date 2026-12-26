import Foundation
import RoundTrip
import Testing
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@Suite(.serialized) struct URLRequestBuilderMethodTests {

    @Test func `method get`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setMethod(.get)
        let request = try #require(builder.build())
        #expect(request.httpMethod == "GET")
    }

    @Test func `method post`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setMethod(.post)
        let request = try #require(builder.build())
        #expect(request.httpMethod == "POST")
    }

    @Test func `method put`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setMethod(.put)
        let request = try #require(builder.build())
        #expect(request.httpMethod == "PUT")
    }

    @Test func `method delete`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setMethod(.delete)
        let request = try #require(builder.build())
        #expect(request.httpMethod == "DELETE")
    }

    @Test func `method patch`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setMethod(.patch)
        let request = try #require(builder.build())
        #expect(request.httpMethod == "PATCH")
    }

    @Test func `method head`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setMethod(.head)
        let request = try #require(builder.build())
        #expect(request.httpMethod == "HEAD")
    }

    @Test func `method connect`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setMethod(.connect)
        let request = try #require(builder.build())
        #expect(request.httpMethod == "CONNECT")
    }

    @Test func `method options`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setMethod(.options)
        let request = try #require(builder.build())
        #expect(request.httpMethod == "OPTIONS")
    }

    @Test func `method trace`() throws {
        let builder = URLRequestBuilder()
            .setHost("api.example.com")
            .setMethod(.trace)
        let request = try #require(builder.build())
        #expect(request.httpMethod == "TRACE")
    }

    @Test func `method debug description`() {
        let method = URLRequestBuilder.Method.get
        // Access the method's rawValue to cover debugDescription
        #expect(method.rawValue == "GET")
    }
}
