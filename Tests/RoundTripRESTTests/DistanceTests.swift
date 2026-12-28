import Foundation
@testable import RoundTripREST
import Testing

@Suite(.serialized) struct DistanceTests {
    @Test func `init with float literal`() {
        let distance: Distance = 42.5; #expect(distance.value == 42.5)
    }

    @Test func `init with zero float literal`() {
        let distance: Distance = 0.0; #expect(distance.value == 0.0)
    }

    @Test func `init with negative float literal`() {
        let distance: Distance = -10.5; #expect(distance.value == -10.5)
    }

    @Test func `decode from double`() throws {
        let data = try #require("42.5".data(using: .utf8))
        #expect(try JSONDecoder().decode(Distance.self, from: data).value == 42.5)
    }

    @Test func `decode from string`() throws {
        let data = try #require("\"42.5\"".data(using: .utf8))
        #expect(try JSONDecoder().decode(Distance.self, from: data).value == 42.5)
    }

    @Test func `decode from invalid string`() throws {
        let data = try #require("\"not a number\"".data(using: .utf8))
        #expect(try JSONDecoder().decode(Distance.self, from: data).value == nil)
    }

    @Test(arguments: ["nan", "NaN", "inf", "-inf", "infinity", "1e400"])
    func `decode from text that is not a finite number`(text: String) throws {
        let data = try JSONEncoder().encode([text])
        #expect(try JSONDecoder().decode([Distance].self, from: data).first?.value == nil)

        // Such a decoder turns these strings into numbers.
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        #expect(try decoder.decode([Distance].self, from: data).first?.value == nil)
    }

    @Test func `decode from null`() throws {
        let data = try #require("null".data(using: .utf8))
        #expect(try JSONDecoder().decode(Distance.self, from: data).value == nil)
    }

    @Test func `encode distance`() throws {
        let distance: Distance = 42.5
        let json = try #require(String(data: JSONEncoder().encode(distance), encoding: .utf8))
        #expect(json == "42.5")
    }

    @Test func `encode nil distance`() throws {
        let data = try #require("null".data(using: .utf8))
        let distance = try JSONDecoder().decode(Distance.self, from: data)
        let json = try #require(String(data: JSONEncoder().encode(distance), encoding: .utf8))
        #expect(json == "null")
    }

    @Test func `equal distances`() {
        let one: Distance = 42.5; let two: Distance = 42.5; #expect(one == two)
    }

    @Test func `unequal distances`() {
        let one: Distance = 42.5; let two: Distance = 50.0; #expect(one != two)
    }

    @Test func `hashable distance`() {
        let one: Distance = 42.5; let two: Distance = 42.5; #expect(one.hashValue == two.hashValue)
    }

    @Test func `distance can be used in set`() {
        let one: Distance = 42.5
        let two: Distance = 50.0
        let three: Distance = 42.5
        #expect(Set([one, two, three]).count == 2)
    }
}
