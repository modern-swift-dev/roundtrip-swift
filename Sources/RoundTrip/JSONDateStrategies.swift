import Foundation

public extension JSONEncoder.DateEncodingStrategy {

    /// Writes dates in ISO 8601 form in GMT with milliseconds, such as `2025-01-31T14:30:00.250Z`.
    ///
    /// Use it when a timestamp must keep its fraction, for example a cursor or an `updated_at` value
    /// that the server compares. `.iso8601`, the default of the clients, writes whole seconds.
    ///
    /// The supported range goes from `Date.distantPast` to the end of the year 9999. Encoding a date
    /// outside it throws `EncodingError.invalidValue`.
    static var iso8601WithMilliseconds: Self {
        .custom { date, encoder in
            // Rounded first: formatting a `Double` can turn `.123` into `.122`.
            let rounded = (date.timeIntervalSince1970 * 1000).rounded()
            // 253,402,300,800 is the start of the year 10000, whose text has five digits for the year.
            guard rounded >= Date.distantPast.timeIntervalSince1970 * 1000, rounded < 253_402_300_800_000 else {
                throw EncodingError.invalidValue(
                    date,
                    .init(codingPath: encoder.codingPath, debugDescription: "The date is outside the range from Date.distantPast to the year 9999.")
                )
            }
            let milliseconds = Int64(rounded)
            let (seconds, remainder) = milliseconds.quotientAndRemainder(dividingBy: 1000)
            let fraction = remainder < 0 ? remainder + 1000 : remainder
            let wholeSeconds = Date(timeIntervalSince1970: TimeInterval(remainder < 0 ? seconds - 1 : seconds))
            let text = Date.ISO8601FormatStyle().format(wholeSeconds)
            var container = encoder.singleValueContainer()
            try container.encode("\(text.dropLast()).\(String(1000 + fraction).dropFirst())Z")
        }
    }
}

public extension JSONDecoder.DateDecodingStrategy {

    /// Reads ISO 8601 dates with or without a fraction of a second.
    ///
    /// This is the default of the clients. `.iso8601` refuses a fraction on some of the supported
    /// platform versions.
    static var iso8601WithOptionalFraction: Self {
        .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = Date(iso8601WithOptionalFraction: text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected an ISO 8601 date, got \(text)")
            }
            return date
        }
    }
}

private extension Date {

    /// The fraction is read apart, so that the rest parses the same way on every platform version.
    init?(iso8601WithOptionalFraction text: String) {
        var wholeSeconds = text
        var fraction = 0.0
        if let point = text.firstIndex(of: ".") {
            let digits = text[text.index(after: point)...].prefix { ("0" ... "9").contains($0) }
            guard !digits.isEmpty, let value = Double("0.\(digits)") else {
                return nil
            }
            fraction = value
            wholeSeconds.removeSubrange(point ..< digits.endIndex)
        }
        guard let date = try? Date.ISO8601FormatStyle().parse(wholeSeconds) else {
            return nil
        }
        self = date.addingTimeInterval(fraction)
    }
}
