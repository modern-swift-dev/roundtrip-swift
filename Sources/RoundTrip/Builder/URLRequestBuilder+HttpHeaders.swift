import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public extension URLRequestBuilder {

    /// Http headers. See https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers
    enum HttpHeader {

        /// `Authorization`
        case authorization(String)

        /// `Accept-Encoding`
        case acceptEncoding(String)

        /// `Accept-Charset`
        case acceptCharset(String)

        /// `Accept-Language`, as the BCP 47 identifier of the locale without its Unicode extension, such as
        /// `zh-Hans-HK`. A locale without a language is sent as `en`.
        case acceptLanguage(Locale)

        /// `Accept-Language`
        case acceptLanguageRaw(String)

        /// `Accept`
        case accept(URLRequestBuilder.MimeType)

        /// `Accept`
        case acceptRaw(String)

        /// `Content-Type`
        case contentType(URLRequestBuilder.MimeType)

        /// `Content-Type`
        case contentTypeRaw(String)

        /// `Content-Length`
        case contentLength(UInt64)

        /// `If-Modified-Since`
        case ifModifiedSince(Date)

        /// `If-Unmodified-Since`
        case ifUnmodifiedSince(Date)

        /// `If-Match`
        case ifMatch(String)

        /// `If-None-Match`
        case ifNoneMatch(String)

        /// `DNT`
        case doNotTrack(Bool)

        /// Return the header name for inclusion
        func getKey() -> String {
            switch self {
                case .doNotTrack:
                    "DNT"
                case .authorization:
                    "Authorization"
                case .acceptCharset:
                    "Accept-Charset"
                case .acceptLanguage:
                    "Accept-Language"
                case .acceptLanguageRaw:
                    "Accept-Language"
                case .acceptEncoding:
                    "Accept-Encoding"
                case .accept:
                    "Accept"
                case .contentLength:
                    "Content-Length"
                case .acceptRaw:
                    "Accept"
                case .ifModifiedSince:
                    "If-Modified-Since"
                case .ifUnmodifiedSince:
                    "If-Unmodified-Since"
                case .ifMatch:
                    "If-Match"
                case .ifNoneMatch:
                    "If-None-Match"
                case .contentType:
                    "Content-Type"
                case .contentTypeRaw:
                    "Content-Type"
            }
        }

        /// Return the value
        func getValue() -> String {
            switch self {
                case let .doNotTrack(value):
                    value ? "1" : "0"
                case let .authorization(value):
                    value
                case let .acceptCharset(value):
                    value
                case let .acceptLanguageRaw(value):
                    value
                case let .acceptLanguage(value):
                    Self.languageTag(of: value)
                case let .acceptEncoding(value):
                    value
                case let .accept(type):
                    type.rawValue
                case let .acceptRaw(value):
                    value
                case let .contentType(type):
                    type.rawValue
                case let .contentLength(size):
                    "\(size)"
                case let .contentTypeRaw(value):
                    value
                case let .ifModifiedSince(date):
                    DateFormatter.httpHeaderFormatter.string(from: date)
                case let .ifUnmodifiedSince(date):
                    DateFormatter.httpHeaderFormatter.string(from: date)
                case let .ifMatch(value):
                    value
                case let .ifNoneMatch(value):
                    value
            }
        }

        /// The BCP 47 identifier without the `u` extension, which holds preferences such as the calendar.
        private static func languageTag(of locale: Locale) -> String {
            guard locale.language.languageCode != nil else {
                return "en"
            }
            var tag: [Substring] = []
            var singleton: Substring?
            for subtag in locale.identifier(.bcp47).split(separator: "-") {
                // A subtag of one character starts an extension. After `x`, the rest is private use.
                if subtag.count == 1, singleton != "x" {
                    singleton = subtag
                }
                if singleton != "u" {
                    tag.append(subtag)
                }
            }
            return tag.joined(separator: "-")
        }

        var debugDescription: String {
            "\(getKey())=\(getValue())"
        }
    }

    /// Add a http header
    ///
    /// It replaces an earlier header with the same name, in any case.
    /// - parameter header: The header to add
    /// - parameter value: The value of the header
    /// - returns: `self`
    func addHeader(_ header: String, value: String) -> Self {
        // Header names are case-insensitive. Two spellings of one name would reach the request in random order.
        if let existing = headers.keys.first(where: { $0.lowercased() == header.lowercased() }) {
            headers[existing] = nil
        }
        headers[header] = value
        return self
    }

    /// Add a http header
    ///
    /// It replaces an earlier header with the same name, in any case.
    /// - parameter header: The header to add
    /// - returns: `self`
    func addHeader(_ header: HttpHeader) -> Self {
        addHeader(header.getKey(), value: header.getValue())
    }

}
