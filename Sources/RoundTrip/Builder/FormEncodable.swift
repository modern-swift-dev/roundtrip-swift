import Foundation

// MARK: - Protocol
public protocol FormEncodable: Sendable {

    /// Serialize to form encoded
    func formEncodableValue() -> String
}

// MARK: - String
extension String: FormEncodable {
    public func formEncodableValue() -> String {
        self
    }
}

// MARK: - Integer
extension Int: FormEncodable {
    public func formEncodableValue() -> String {
        "\(self)"
    }
}

extension Int8: FormEncodable {
    public func formEncodableValue() -> String {
        "\(self)"
    }
}

extension Int16: FormEncodable {
    public func formEncodableValue() -> String {
        "\(self)"
    }
}

extension Int32: FormEncodable {
    public func formEncodableValue() -> String {
        "\(self)"
    }
}

extension Int64: FormEncodable {
    public func formEncodableValue() -> String {
        "\(self)"
    }
}

extension UInt: FormEncodable {
    public func formEncodableValue() -> String {
        "\(self)"
    }
}

extension UInt8: FormEncodable {
    public func formEncodableValue() -> String {
        "\(self)"
    }
}

extension UInt16: FormEncodable {
    public func formEncodableValue() -> String {
        "\(self)"
    }
}

extension UInt32: FormEncodable {
    public func formEncodableValue() -> String {
        "\(self)"
    }
}

extension UInt64: FormEncodable {
    public func formEncodableValue() -> String {
        "\(self)"
    }
}

// MARK: - Double / Floats
private extension BinaryFloatingPoint where Self: LosslessStringConvertible {

    /// The shortest decimal that reads back as the same value, without an exponent.
    var decimalDescription: String {
        guard !isNaN else {
            return "NaN"
        }
        guard isFinite else {
            return self < 0 ? "-Infinity" : "Infinity"
        }

        // `description` is exact, but uses an exponent for very large and very small values.
        let parts = magnitude.description.split(separator: "e")
        let mantissa = parts[0].split(separator: ".")
        let exponent = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
        var integer = String(mantissa[0])
        var fraction = mantissa.count > 1 && mantissa[1] != "0" ? String(mantissa[1]) : ""

        if exponent > 0 {
            fraction = fraction.padding(toLength: max(exponent, fraction.count), withPad: "0", startingAt: 0)
            integer += fraction.prefix(exponent)
            fraction = String(fraction.dropFirst(exponent))
        } else if exponent < 0 {
            fraction = String(repeating: "0", count: -exponent - 1) + integer + fraction
            integer = "0"
        }

        let sign = sign == .minus ? "-" : ""
        return fraction.isEmpty ? "\(sign)\(integer)" : "\(sign)\(integer).\(fraction)"
    }
}

extension Float: FormEncodable {
    public func formEncodableValue() -> String {
        decimalDescription
    }
}

extension Double: FormEncodable {
    public func formEncodableValue() -> String {
        decimalDescription
    }
}

// MARK: - Bool
extension Bool: FormEncodable {

    public func formEncodableValue() -> String {
        self ? "true" : "false"
    }
}

// MARK: - Data
extension Data: FormEncodable {

    public func formEncodableValue() -> String {
        base64EncodedString()
    }
}

// MARK: - Date
extension Date: FormEncodable {
    public func formEncodableValue() -> String {
        ISO8601Format(.iso8601(timeZone: .gmt))
    }
}
