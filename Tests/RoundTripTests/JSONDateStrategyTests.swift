import Foundation
@testable import RoundTrip
import Testing

/// `1970-01-01T00:00:01.500Z` and other dates whose milliseconds must survive JSON.
struct JSONDateStrategyTests {

    private func encode(_ date: Date) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601WithMilliseconds
        return try #require(String(bytes: encoder.encode([date]), encoding: .utf8))
    }

    private func decode(_ text: String, with decoder: JSONDecoder) throws -> Date {
        try #require(try decoder.decode([Date].self, from: Data("[\"\(text)\"]".utf8)).first)
    }

    private func lenientDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601WithOptionalFraction
        return decoder
    }

    @Test(arguments: [
        (1_780_000_000.123, "2026-05-28T20:26:40.123Z"),
        (1_780_000_000.0, "2026-05-28T20:26:40.000Z"),
        (1_780_000_000.9996, "2026-05-28T20:26:41.000Z"),
        (1_780_000_000.007, "2026-05-28T20:26:40.007Z"),
        (-0.25, "1969-12-31T23:59:59.750Z")
    ])
    func `encodes a date with its milliseconds`(seconds: Double, expected: String) throws {
        #expect(try encode(Date(timeIntervalSince1970: seconds)) == "[\"\(expected)\"]")
    }

    @Test(arguments: [
        ("2026-05-28T20:26:40Z", 1_780_000_000.0),
        ("2026-05-28T20:26:40.123Z", 1_780_000_000.123),
        ("2026-05-28T20:26:40.5Z", 1_780_000_000.5),
        ("2026-05-28T20:26:40.123456Z", 1_780_000_000.123456),
        ("2026-05-28T22:26:40.123+02:00", 1_780_000_000.123)
    ])
    func `decodes dates with and without a fraction`(text: String, seconds: Double) throws {
        for decoder in [lenientDecoder(), RoundTripSupport.makeJSONDecoder()] {
            #expect(try abs(decode(text, with: decoder).timeIntervalSince1970 - seconds) < 0.000001)
        }
    }

    @Test(arguments: ["2026-05-28", "2026-05-28T20:26:40", "2026-05-28T20:26:40.Z", "2026-05-28T20:26:40.1x3Z", "today", ""])
    func `refuses text that is not a date-time`(text: String) {
        #expect(throws: DecodingError.self) { try decode(text, with: lenientDecoder()) }
    }

    @Test func `every millisecond of a second survives a round trip`() throws {
        for millisecond in 0 ..< 1000 {
            let fraction = String(1000 + millisecond).dropFirst()
            let text = "2026-05-28T20:26:40.\(fraction)Z"
            #expect(try encode(decode(text, with: lenientDecoder())) == "[\"\(text)\"]")
        }
    }

    @Test func `the default encoder still writes whole seconds`() throws {
        let data = try RoundTripSupport.makeJSONEncoder().encode(["at": Date(timeIntervalSince1970: 1_780_000_000.123)])
        #expect(String(bytes: data, encoding: .utf8)?.contains("\"2026-05-28T20:26:40Z\"") == true)
    }
}
