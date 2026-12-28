import Foundation
#if canImport(Kronos) && !os(watchOS)
    private import Kronos
#endif
#if canImport(os)
    import os
#endif

@usableFromInline package enum RoundTripSupport {
    #if canImport(os)
        private static let log = OSLog(subsystem: "RoundTrip", category: "HTTP")
        private static let logger = Logger(log)

        static var isDebugLoggingEnabled: Bool {
            log.isEnabled(type: .debug)
        }
    #else
        /// Without the unified logging system, debug messages are not logged.
        static var isDebugLoggingEnabled: Bool {
            false
        }
    #endif

    /// The JSON encoder both modules use by default.
    @usableFromInline package static func makeJSONEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        encoder.dataEncodingStrategy = .base64
        encoder.keyEncodingStrategy = .useDefaultKeys
        return encoder
    }

    /// The JSON decoder both modules use by default.
    @usableFromInline package static func makeJSONDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .throw
        decoder.dateDecodingStrategy = .iso8601WithOptionalFraction
        decoder.dataDecodingStrategy = .base64
        decoder.keyDecodingStrategy = .useDefaultKeys
        return decoder
    }

    static let posixCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    static let isoDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static let isoTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    /// The domain and code of an error, which are safe to log publicly.
    ///
    /// The description of an error can hold a URL with credentials in its query, response headers
    /// or a response body.
    package static func logSummary(of error: any Error) -> String {
        switch error as? ApiError {
            case let .unknown(underlying?):
                return logSummary(of: underlying)
            case let .responseDecodingFailed(_, underlying):
                return logSummary(of: underlying)
            default:
                let error = error as NSError
                return "\(error.domain) \(error.code)"
        }
    }

    static func log(_ error: any Error, message: String? = nil) {
        let summary = logSummary(of: error)
        #if canImport(os)
            let description = String(describing: error)
            if let message {
                logger.error("\(message, privacy: .public) --> \(summary, privacy: .public): \(description, privacy: .private)")
            } else {
                logger.error("\(summary, privacy: .public): \(description, privacy: .private)")
            }
        #else
            // Without the unified logging system, errors go to standard error.
            let line = if let message {
                "[RoundTrip] \(message) --> \(summary)\n"
            } else {
                "[RoundTrip] \(summary)\n"
            }
            FileHandle.standardError.write(Data(line.utf8))
        #endif
    }

    static func logDebug(_ message: @autoclosure () -> String) {
        guard isDebugLoggingEnabled else {
            return
        }
        #if canImport(os)
            let description = message()
            logger.debug("\(description, privacy: .public)")
        #endif
    }

    static func isCapturable(_ error: any Error) -> Bool {
        if let urlError = error as? URLError {
            switch urlError.code {
                case .notConnectedToInternet,
                     .cannotFindHost,
                     .cannotConnectToHost,
                     .timedOut,
                     .networkConnectionLost,
                     .dataNotAllowed,
                     .dnsLookupFailed,
                     .cannotLoadFromNetwork,
                     .callIsActive,
                     .internationalRoamingOff,
                     .httpTooManyRedirects,
                     .resourceUnavailable,
                     .appTransportSecurityRequiresSecureConnection,
                     .redirectToNonExistentLocation,
                     .cannotCloseFile,
                     .cannotCreateFile,
                     .cannotMoveFile,
                     .cannotOpenFile,
                     .cannotWriteToFile,
                     .noPermissionsToReadFile,
                     .unsupportedURL,
                     .badURL,
                     .fileDoesNotExist,
                     .fileIsDirectory,
                     .badServerResponse,
                     .dataLengthExceedsMaximum,
                     .cannotDecodeContentData,
                     .cannotDecodeRawData,
                     .cannotParseResponse,
                     .downloadDecodingFailedMidStream,
                     .downloadDecodingFailedToComplete,
                     .zeroByteResource,
                     .userAuthenticationRequired,
                     .userCancelledAuthentication,
                     .secureConnectionFailed,
                     .serverCertificateHasBadDate,
                     .serverCertificateUntrusted,
                     .serverCertificateHasUnknownRoot,
                     .serverCertificateNotYetValid,
                     .cancelled:
                    return false
                default:
                    return true
            }
        }

        if let cocoaError = error as? CocoaError {
            switch cocoaError.code {
                case .fileWriteOutOfSpace,
                     .coderReadCorrupt,
                     .coderInvalidValue,
                     .coderValueNotFound:
                    return true
                default:
                    return false
            }
        }

        if error is POSIXError {
            return false
        }

        return false
    }

    #if !canImport(FoundationNetworking)
        /// Transfer metrics and background downloads use these helpers on Apple platforms only.
        /// swift-corelibs-foundation has neither `MeasurementFormatter` nor `URL.cachesDirectory`.
        static func shortDuration(_ duration: TimeInterval) -> String {
            let formatter = MeasurementFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.unitStyle = .short
            formatter.unitOptions = .naturalScale
            return formatter.string(from: Measurement(value: duration, unit: UnitDuration.seconds))
        }

        static func byteCount(_ count: Int64) -> String {
            let formatter = ByteCountFormatter()
            formatter.formattingContext = .standalone
            formatter.countStyle = .binary
            return formatter.string(fromByteCount: count)
        }

        static func downloadDirectory() throws -> URL {
            let bundleIdentifier = Bundle.main.bundleIdentifier ?? "app-cache"
            let directory = URL.cachesDirectory
                .appendingPathComponent("\(bundleIdentifier)-cache", isDirectory: true)
                .appendingPathComponent("downloads", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            var mutableDirectory = directory
            try mutableDirectory.setResourceValues(resourceValues)
            return mutableDirectory
        }
    #endif

    /// Whether a file can be uploaded. `URLSession` sends an empty body for a missing file, and
    /// never sends one that it cannot read.
    package static func isReadableFile(at url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().path
        let type = try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType
        return type == .typeRegular && FileManager.default.isReadableFile(atPath: path)
    }

    package static func fileSize(at url: URL) -> Int64? {
        do {
            // The attributes of a symbolic link describe the link, not the file.
            let attributes = try FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
            if let size = attributes[.size] as? NSNumber {
                return size.int64Value
            }
            return attributes[.size] as? Int64
        } catch {
            log(error)
            return nil
        }
    }
}

package extension Date {
    static var monotonic: Date {
        #if canImport(Kronos) && !os(watchOS)
            Clock.now ?? Date()
        #else
            Date()
        #endif
    }
}
