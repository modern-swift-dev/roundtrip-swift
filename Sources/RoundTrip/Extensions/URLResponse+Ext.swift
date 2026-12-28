import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public extension URLResponse {

    /// Returns the HTTP status code if this is an HTTPURLResponse, nil otherwise
    private var httpStatusCode: Int? {
        (self as? HTTPURLResponse)?.statusCode
    }

    /// return true if the code is in the 200-299 range
    var is2xx: Bool {
        guard let code = httpStatusCode else {
            return false
        }
        return (200 ..< 300).contains(code)
    }

    /// return true if the code is in the 300-399 range
    var is3xx: Bool {
        guard let code = httpStatusCode else {
            return false
        }
        return (300 ..< 400).contains(code)
    }

    /// return true if the code is in the 400-499 range
    var is4xx: Bool {
        guard let code = httpStatusCode else {
            return false
        }
        return (400 ..< 500).contains(code)
    }

    /// return true if the code is in the 500-599 range
    var is5xx: Bool {
        guard let code = httpStatusCode else {
            return false
        }
        return (500 ..< 600).contains(code)
    }

    /// Return true if status code is 200
    var is200: Bool {
        httpStatusCode == 200
    }

    /// Return true if status code is 201
    var is201: Bool {
        httpStatusCode == 201
    }

    /// Return true if status code is 302
    var is302: Bool {
        httpStatusCode == 302
    }

    /// Return true if status code is 304
    var is304: Bool {
        httpStatusCode == 304
    }

    /// Return true if status code is 400
    var is400: Bool {
        httpStatusCode == 400
    }

    /// Return true if status code is 401
    var is401: Bool {
        httpStatusCode == 401
    }

    /// Return true if status code is 403
    var is403: Bool {
        httpStatusCode == 403
    }

    /// Return true if status code is 404
    var is404: Bool {
        httpStatusCode == 404
    }

    /// Return true if status code is 500
    var is500: Bool {
        httpStatusCode == 500
    }

    /// Return true if status code is 503
    var is503: Bool {
        httpStatusCode == 503
    }

    /// The date of the `Last-Modified` header, in any of the three formats of RFC 9110.
    var lastModified: Date? {
        httpDate(header: "Last-Modified")
    }

    /// The date of the `Expires` header, in any of the three formats of RFC 9110.
    var expires: Date? {
        httpDate(header: "Expires")
    }

    private func httpDate(header: String) -> Date? {
        guard let text = (self as? HTTPURLResponse)?.value(forHTTPHeaderField: header) else {
            return nil
        }
        // RFC 9110, section 5.6.7: recipients accept the preferred format and the two obsolete ones.
        return [DateFormatter.httpHeaderFormatter, .rfc850Formatter, .asctimeFormatter]
            .lazy
            .compactMap { $0.date(from: text) }
            .first
    }

    /// Return the etag of this response
    var etag: String? {
        guard let response = self as? HTTPURLResponse else {
            return nil
        }
        // Header field lookup is case-insensitive in HTTP, but allHeaderFields dictionary is case-sensitive
        // HTTPURLResponse normalizes header names, so we need to find the key case-insensitively
        for (key, value) in response.allHeaderFields {
            if let keyString = key as? String,
               keyString.lowercased() == "etag",
               let valueString = value as? String {
                return valueString
            }
        }
        return nil
    }

}

private extension DateFormatter {
    /// Such as `Sunday, 06-Nov-94 08:49:37 GMT`.
    static let rfc850Formatter: DateFormatter = {
        let formatter = httpDateFormatter("EEEE, dd-MMM-yy HH:mm:ss 'GMT'")
        // A year that would be more than 50 years ahead is in the past century.
        formatter.twoDigitStartDate = RoundTripSupport.posixCalendar.date(byAdding: .year, value: -50, to: Date())
        return formatter
    }()

    /// Such as `Sun Nov  6 08:49:37 1994`.
    static let asctimeFormatter = httpDateFormatter("EEE MMM d HH:mm:ss yyyy")

    static func httpDateFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = format
        return formatter
    }
}
