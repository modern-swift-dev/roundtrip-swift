import Foundation
@testable import RoundTripREST
import Testing

@Suite(.serialized) struct UnixTimestampTests {
    private let date = Date(timeIntervalSince1970: 1_700_000_000.123)

    @Test func `initializes from values and date`() {
        #expect(UnixTimestamp(value: 1_700_000_000_000).value == 1_700_000_000_000)
        #expect(UnixTimestamp(value: date).value == 1_700_000_000_123)
        #expect(UnixTimestamp(value: 0).date == Date(timeIntervalSince1970: 0))
    }

    @Test func `date conversion preserves milliseconds`() {
        let timestamp = UnixTimestamp(value: 1_700_000_000_123)
        #expect(abs(timestamp.date.timeIntervalSince1970 - date.timeIntervalSince1970) < 0.001)
    }

    @Test func `encodes and decodes boundary values`() throws {
        for value in [Int64.max, -1_700_000_000_000, 1_700_000_000_000] {
            let timestamp = UnixTimestamp(value: value)
            let decoded = try JSONDecoder().decode(UnixTimestamp.self, from: JSONEncoder().encode(timestamp))
            #expect(decoded.value == value)
        }
    }

    @Test func `decodes JSON`() throws {
        let data = try #require("1700000000000".data(using: .utf8))
        #expect(try JSONDecoder().decode(UnixTimestamp.self, from: data).value == 1_700_000_000_000)
    }

    @Test func `rounds a date to the nearest millisecond`() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601WithOptionalFraction

        for millisecond in 0 ..< 1000 {
            let text = "2026-05-28T20:26:40.\(String(1000 + millisecond).dropFirst())Z"
            let decoded = try decoder.decode([Date].self, from: JSONEncoder().encode([text]))

            #expect(UnixTimestamp(value: try #require(decoded.first)).value == 1_780_000_000_000 + Int64(millisecond))
        }
    }

    @Test(arguments: [
        (Double.greatestFiniteMagnitude, Int64.max),
        (-Double.greatestFiniteMagnitude, Int64.min),
        (.infinity, Int64.max),
        (-.infinity, Int64.min),
        (.nan, 0)
    ])
    func `clamps a date that does not fit`(interval: Double, expected: Int64) {
        #expect(UnixTimestamp(value: Date(timeIntervalSince1970: interval)).value == expected)
    }
}
