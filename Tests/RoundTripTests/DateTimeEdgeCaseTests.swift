import Foundation
import RoundTrip
import Testing

struct DateTimeEdgeCaseTests {
    @Test func `returns no interval when the clock change puts the start after the end`() throws {
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        let start = Time(hours: 2, minutes: 30, seconds: 0)
        let end = Time(hours: 3, minutes: 0, seconds: 0)

        #expect(TimelessDate(year: 2026, month: 3, day: 8).interval(start: start, end: end, timeZone: newYork) == nil)
        #expect(TimelessDate(year: 2026, month: 3, day: 9).interval(start: start, end: end, timeZone: newYork)?.duration == 1800)
    }

    @Test(arguments: [
        Double.greatestFiniteMagnitude,
        -Double.greatestFiniteMagnitude,
        .infinity,
        .nan,
        // The year 10000, and half a millisecond before it, which rounds up.
        253_402_300_800,
        253_402_300_799.9996,
        Date.distantPast.timeIntervalSince1970 - 0.001
    ])
    func `refuses to encode a date outside the supported range`(interval: Double) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601WithMilliseconds

        #expect {
            _ = try encoder.encode(["at": Date(timeIntervalSince1970: interval)])
        } throws: { error in
            guard case let .invalidValue(_, context) = error as? EncodingError else {
                return false
            }
            return context.codingPath.map(\.stringValue) == ["at"] && !context.debugDescription.isEmpty
        }
    }

    @Test(arguments: [
        (Date.distantPast.timeIntervalSince1970, "0001-01-01T00:00:00.000Z"),
        (253_402_300_799.999, "9999-12-31T23:59:59.999Z")
    ])
    func `encodes the ends of the supported range`(interval: Double, text: String) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601WithMilliseconds

        let json = try encoder.encode([Date(timeIntervalSince1970: interval)])

        #expect(String(bytes: json, encoding: .utf8) == "[\"\(text)\"]")
    }

    @Test(arguments: ["14:30:00", "14:30:00.1", "14:30:00.123456", "14:30:00.000000000", "14.30.00"])
    func `decodes a time and ignores its fraction`(text: String) throws {
        let time = try JSONDecoder().decode([Time].self, from: JSONEncoder().encode([text]))

        #expect(time == [Time(hours: 14, minutes: 30, seconds: 0)])
    }

    @Test(arguments: ["", "14:30", "14:30:00.", "14:30:00.5Z", "14:30:00,5", "25:00:00.1", "noon"])
    func `names the field and the value of an invalid time`(text: String) throws {
        try expectDataCorrupted(Schedule.self, json: ["opens": text, "on": "2026-03-08"], field: "opens", value: text)
    }

    @Test(arguments: ["", "2026-03", "08/03/2026x", "today"])
    func `names the field and the value of an invalid date`(text: String) throws {
        try expectDataCorrupted(Schedule.self, json: ["opens": "14:30:00", "on": text], field: "on", value: text)
    }

    private func expectDataCorrupted(_ type: (some Decodable).Type, json: [String: String], field: String, value: String) throws {
        let data = try JSONEncoder().encode(json)

        #expect {
            _ = try JSONDecoder().decode(type, from: data)
        } throws: { error in
            guard case let .dataCorrupted(context) = error as? DecodingError else {
                return false
            }
            return context.codingPath.map(\.stringValue) == [field] && context.debugDescription.contains("\"\(value)\"")
        }
    }
}

private struct Schedule: Decodable {
    let opens: Time
    let on: TimelessDate
}
