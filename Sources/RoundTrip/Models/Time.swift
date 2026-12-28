import Foundation

/// A time structure that allows to exchange time-only
public struct Time: Equatable, Hashable, Sendable {

    /// The hour of the time
    public let hours: UInt

    /// The minute of the time
    public let minutes: UInt

    /// The second of the time
    public let seconds: UInt

    /// Initializer
    /// - parameter hours: The number of hours
    /// - parameter minutes: The number of minutes
    /// - parameter seconds: The number of seconds
    public init(hours: UInt, minutes: UInt, seconds: UInt) {
        self.hours = (0 ..< 24).contains(hours) ? hours : 23
        self.minutes = (0 ..< 60).contains(minutes) ? minutes : 59
        self.seconds = (0 ..< 60).contains(seconds) ? seconds : 59
    }
}

// MARK: - Operators
public extension Time {

    /// Adds seconds to a time of day, wrapping past midnight. The result is rounded down to a whole second.
    static func + (lhs: Time, rhs: TimeInterval) -> Time {
        .init(interval: lhs.timeInterval + rhs)
    }

    /// Subtracts seconds from a time of day, wrapping before midnight: midnight minus one second is
    /// `23:59:59`. The result is rounded down to a whole second.
    static func - (lhs: Time, rhs: TimeInterval) -> Time {
        .init(interval: lhs.timeInterval - rhs)
    }

    /// Adds two times as offsets from midnight, wrapping past midnight.
    static func + (lhs: Time, rhs: Time) -> Time {
        .init(interval: lhs.timeInterval + rhs.timeInterval)
    }

    /// Subtracts two times as offsets from midnight. The result stops at `00:00:00` and does not wrap.
    static func - (lhs: Time, rhs: Time) -> Time {
        .init(interval: max(0, lhs.timeInterval - rhs.timeInterval))
    }
}

// MARK: - TimeInterval
public extension Time {

    /// Initialize from a time interval
    init(interval: TimeInterval) {
        let components = RoundTripSupport.posixCalendar.dateComponents([.hour, .minute, .second], from: Date(timeIntervalSince1970: interval))
        hours = UInt(components.hour ?? 0)
        minutes = UInt(components.minute ?? 0)
        seconds = UInt(components.second ?? 0)
    }

    /// Return as a time interval
    var timeInterval: TimeInterval {
        (3600.0 * TimeInterval(hours))
            + (60.0 * TimeInterval(minutes))
            + TimeInterval(seconds)
    }
}

// MARK: - Utilities
public extension Time {

    /// Return with time as a date object
    func asDate(timeZone: TimeZone) -> Date? {
        var calendar = RoundTripSupport.posixCalendar
        calendar.timeZone = timeZone
        return calendar.date(
            bySettingHour: Int(hours),
            minute: Int(minutes),
            second: Int(seconds),
            of: Date.monotonic
        )
    }
}

// MARK: - FormEncodable
extension Time: FormEncodable {

    /// Return with time as a string
    public var asString: String? {
        guard let date = asDate(timeZone: .gmt) else {
            return nil
        }
        return RoundTripSupport.isoTimeFormatter.string(from: date)
    }

    /// Returns the time as `HH:mm:ss`.
    public func formEncodableValue() -> String {
        asString ?? "00:00:00"
    }
}

// MARK: - Comparable
extension Time: Comparable {
    /// Orders times within one day, starting at midnight.
    public static func < (lhs: Time, rhs: Time) -> Bool {
        lhs.timeInterval < rhs.timeInterval
    }
}

// MARK: - Codable
extension Time: Codable {

    /// Decodes a time of day written as `HH:mm:ss` on the 24-hour clock, such as `14:30:00`.
    ///
    /// A fraction of a second, such as `14:30:00.123456`, is accepted and ignored. So are another
    /// separator and a missing leading zero, as in `2.3.4`.
    ///
    /// - throws: `DecodingError.dataCorrupted` for text that is not a time.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)

        // Some encoders, such as Python's, write the fraction only when it is not zero.
        let wholeSeconds = text.replacing(/(:\d{1,2}:\d{1,2})\.\d+$/) { $0.output.1 }
        guard let date = RoundTripSupport.isoTimeFormatter.date(from: wholeSeconds) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected a time as HH:mm:ss, got \"\(text)\"")
        }

        let components = RoundTripSupport.posixCalendar.dateComponents([.hour, .minute, .second], from: date)
        hours = UInt(components.hour ?? 0)
        minutes = UInt(components.minute ?? 0)
        seconds = UInt(components.second ?? 0)
    }

    /// Encode
    public func encode(to encoder: any Encoder) throws {
        guard let date = RoundTripSupport.posixCalendar.date(bySettingHour: Int(hours), minute: Int(minutes), second: Int(seconds), of: Date.monotonic) else {
            throw CocoaError(.coderInvalidValue)
        }
        var container = encoder.singleValueContainer()
        let time = RoundTripSupport.isoTimeFormatter.string(from: date)
        try container.encode(time)
    }
}

public extension Date {

    /// Returns the time of day of this date in a time zone, without fractions of a second.
    func asTime(_ timeZone: TimeZone) -> Time {
        var calendar = RoundTripSupport.posixCalendar
        calendar.timeZone = timeZone
        let hours = UInt(calendar.component(.hour, from: self))
        let minutes = UInt(calendar.component(.minute, from: self))
        let seconds = UInt(calendar.component(.second, from: self))
        return .init(hours: hours, minutes: minutes, seconds: seconds)
    }
}

public extension Time {

    /// The current time of day in GMT. See ``monotonic(tz:)`` for the clock it reads.
    static var monotonic: Time {
        .monotonic()
    }

    /// Midnight, `00:00:00`.
    static var startOfDay: Time {
        .init(hours: 0, minutes: 0, seconds: 0)
    }

    /// Noon, `12:00:00`.
    static var noon: Time {
        .init(hours: 12, minutes: 00, seconds: 00)
    }

    /// The last whole second of the day, `23:59:59`.
    static var endOfDay: Time {
        .init(hours: 23, minutes: 59, seconds: 59)
    }

    /// Returns the current time of day in a time zone.
    ///
    /// It reads the Kronos clock when the app has synchronized it, and the device clock otherwise.
    /// RoundTrip does not start a synchronization. watchOS and Linux always use the device clock.
    static func monotonic(tz: TimeZone = .gmt) -> Time {
        Date.monotonic.asTime(tz)
    }

}
