import Foundation
import RoundTrip

/// A Unix timestamp stored as milliseconds since 1970.
public struct UnixTimestamp: Codable, Sendable {
    /// The timestamp in milliseconds since 1970.
    public var value: Int64

    /// The corresponding date.
    public var date: Date {
        Date(timeIntervalSince1970: Double(value) / 1000)
    }

    /// Creates a timestamp from milliseconds since 1970.
    public init(value: Int64) {
        self.value = value
    }

    /// Creates a timestamp from a date, rounded to the nearest millisecond.
    ///
    /// A date too far in the past or future for ``value`` gives `Int64.min` or `Int64.max`, and a date
    /// that is not a number gives `0`.
    public init(value: Date) {
        let milliseconds = (value.timeIntervalSince1970 * 1000).rounded()
        self.value = Int64(exactly: milliseconds) ?? (milliseconds > 0 ? .max : milliseconds < 0 ? .min : 0)
    }

    /// Decodes an integer number of milliseconds since 1970.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        value = try container.decode(Int64.self)
    }

    /// Encodes ``value`` as an integer number of milliseconds since 1970.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(self.value)
    }

    /// The current network-adjusted timestamp when available.
    public static var now: UnixTimestamp {
        .init(value: Date.monotonic)
    }
}
