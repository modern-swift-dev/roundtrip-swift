import Foundation
@testable import RoundTripREST
import Testing

@Suite(.serialized) struct LocalizedDataTests {
    @Test func `initialization and subscript`() {
        var data: LocalizedData<String> = [.init("en"): "Hello", .init("fr"): "Bonjour"]
        #expect(!data.isEmpty)
        #expect(data.values.count == 2)
        #expect(data[.init("en")] == "Hello")
        data[.init("en")] = "Hi"
        data[.init("fr")] = nil
        #expect(data[.init("en")] == "Hi")
        #expect(data[.init("fr")] == nil)
    }

    @Test func `dictionary initialization and supported languages`() {
        let data = LocalizedData([.init("en"): "Hello", .init("de"): "Hallo"])
        #expect(data[.init("en")] == "Hello")
        #expect(data.supportedLanguages.contains(.init("de")))
    }

    @Test func `encodes and decodes`() throws {
        let json = #"{"values":{"en":"Hello","fr":"Bonjour"}}"#
        let encoded = try #require(json.data(using: .utf8))
        let decoded = try JSONDecoder().decode(LocalizedData<String>.self, from: encoded)
        #expect(decoded[.init("en")] == "Hello")
        #expect(decoded[.init("fr")] == "Bonjour")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(try String(bytes: encoder.encode(decoded), encoding: .utf8) == json)
    }

    @Test func `supports other value types`() throws {
        var data = LocalizedData<[String]>()
        data[.init("en")] = ["one", "two"]
        data[.init("fr")] = ["un", "deux"]
        let decoded = try JSONDecoder().decode(LocalizedData<[String]>.self, from: JSONEncoder().encode(data))
        #expect(decoded[.init("en")] == ["one", "two"])
    }

    @Test func `reads and replaces a value under an equal language code`() throws {
        let json = Data(#"{"values":{"EN":"Hello"}}"#.utf8)
        var data = try JSONDecoder().decode(LocalizedData<String>.self, from: json)
        #expect(data[.init("en")] == "Hello")
        #expect(data[.init("En")] == "Hello")

        data[.init("en")] = "Hi"

        #expect(data.values == ["Hi"])
        #expect(data[.init("EN")] == "Hi")

        data[.init("EN")] = nil

        #expect(data.isEmpty)
    }

    @Test func `keeps the last value of equal language codes in a literal`() {
        let data: LocalizedData<String> = [.init("en"): "Hello", .init("EN"): "Hi"]

        #expect(data.values == ["Hi"])
        #expect(data[.init("en")] == "Hi")
    }
}
