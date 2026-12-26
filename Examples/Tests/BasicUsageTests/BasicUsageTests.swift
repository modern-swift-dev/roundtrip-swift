@testable import BasicUsage
import Testing

@Suite(.serialized)
struct BasicUsageTests {
    @Test
    func `example configuration provides the example base URL`() {
        #expect(ExampleConfiguration.baseURL?.absoluteString == "https://example.com")
        #expect(ExampleBaseURLProvider().baseURL == ExampleConfiguration.baseURL)
    }

    @Test
    func `example API key provider has no configured key`() async {
        #expect(await ExampleAPIKeyProvider().apiKey == nil)
    }
}
