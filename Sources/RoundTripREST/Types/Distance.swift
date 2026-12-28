import Foundation

/// A distance value that accepts either a JSON number or a numeric string.
public struct Distance: Codable, Hashable, Sendable, ExpressibleByFloatLiteral {

    /// The decoded distance, or `nil` when the source value is not a finite number.
    public var value: Double?

    /// Creates a distance from a floating-point literal.
    public init(floatLiteral value: Double) {
        self.value = value
    }

    /// Decodes a number or a numeric string. Any other value, `null`, `"nan"` and `"inf"` included,
    /// gives a `nil` ``value`` and does not throw.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let d = try? container.decode(Double.self), d.isFinite {
            value = d
        } else if let s = try? container.decode(String.self), let d = Double(s), d.isFinite {
            value = d
        } else {
            value = nil
        }
    }

    /// Encodes ``value`` as a single JSON number, or `null` when it is `nil`.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}
