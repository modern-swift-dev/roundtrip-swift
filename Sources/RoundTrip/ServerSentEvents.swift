import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// An event received from a `text/event-stream` response.
///
/// Field semantics follow the WHATWG HTML server-sent events specification.
public struct ServerSentEvent: Sendable, Hashable {

    /// The event type. The server sets it with the `event` field; it defaults to `message`.
    public var event: String

    /// The event payload. Multiple `data` lines are joined with a line feed.
    public var data: String

    /// The last event ID the stream set before this event, or `nil` when none is set.
    ///
    /// The ID carries over to later events until the server sends another `id` field.
    /// Send it in a `Last-Event-ID` header to resume the stream after reconnecting.
    public var id: String?

    /// The reconnection time the stream set before this event, or `nil` when none is set.
    ///
    /// The value carries over to later events until the server sends another `retry` field.
    public var retry: Duration?

    /// Creates an event.
    public init(event: String = "message", data: String, id: String? = nil, retry: Duration? = nil) {
        self.event = event
        self.data = data
        self.id = id
        self.retry = retry
    }
}

/// The events of a `text/event-stream` response, delivered as the server sends them.
///
/// Iteration ends when the server closes the stream. An incomplete trailing event is discarded.
/// Cancelling the iterating task closes the connection. Otherwise the connection stays open
/// until the sequence and its iterators are released.
///
/// On Apple platforms, iteration also ends without an error when an HTTP/1.1 connection closes between
/// two chunks of an unfinished response, because `URLSession` does not report it. On Linux, iteration
/// throws. To detect a stream that was cut off, let the server send an event that marks the end.
///
/// On Apple platforms the server has to wait for a slow reader. On Linux the stream fails with
/// `URLError.dataLengthExceedsMaximum` when more than 16 MiB wait, after delivering what arrived.
public struct ServerSentEvents: AsyncSequence, Sendable {
    /// The events of the stream.
    public typealias Element = ServerSentEvent
    /// The error of a stream that fails while it is read.
    public typealias Failure = any Error

    package static let mimeType = "text/event-stream"

    private let bytes: ResponseBodyBytes

    init(bytes: ResponseBodyBytes) {
        self.bytes = bytes
    }

    /// What a stream throws for a status its caller rejects.
    package enum InvalidStatusError: Sendable {
        /// `ApiError.invalidStatusCode` with the status only. The connection closes without reading the body.
        case statusCode

        /// `ApiError.invalidStatusCode` with an `ApiResponse` holding the body and headers.
        /// The body is read to its end before the connection closes.
        case statusCodeAndResponse
    }

    /// Creates the events of a response once its headers arrive, or closes the connection and throws.
    ///
    /// - parameter bytes: The response body
    /// - parameter response: The response
    /// - parameter isValidStatus: Whether the caller accepts a status
    /// - parameter invalidStatusError: What to throw for a rejected status
    /// - throws: `URLError(.badServerResponse)` when the response is not HTTP,
    ///   `ApiError.invalidStatusCode` for a rejected status, `ApiError.responseDecodingFailed` when
    ///   the response is not `text/event-stream`, or the transfer error mapped to an `ApiError`
    ///   while reading a rejected body.
    package init(
        bytes: ResponseBodyBytes,
        response: URLResponse,
        isValidStatus: (Int) -> Bool,
        invalidStatusError: InvalidStatusError
    ) async throws {
        guard let response = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw URLError(.badServerResponse)
        }

        guard isValidStatus(response.statusCode) else {
            switch invalidStatusError {
                case .statusCode:
                    bytes.task.cancel()
                    throw ApiError.invalidStatusCode(response.statusCode)
                case .statusCodeAndResponse:
                    let data = try await Self.readToEnd(bytes)
                    throw ApiError.invalidStatusCode(response.statusCode, ApiResponse(data: data, response: response))
            }
        }

        guard response.mimeType?.lowercased() == Self.mimeType else {
            bytes.task.cancel()
            throw ApiError.responseDecodingFailed(nil, URLError(.cannotParseResponse))
        }

        self.init(bytes: bytes)
    }

    private static func readToEnd(_ bytes: ResponseBodyBytes) async throws -> Data {
        defer {
            bytes.task.cancel()
        }
        do {
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
            }
            return data
        } catch {
            throw error.asApiError
        }
    }

    /// Creates an iterator over the events. Iterate a stream once.
    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(bytes: bytes.makeAsyncIterator(), task: bytes.task)
    }

    /// Iterates the events of a stream.
    public struct AsyncIterator: AsyncIteratorProtocol {
        private var reader: Reader

        init(bytes: ResponseBodyBytes.AsyncIterator, task: URLSessionDataTask) {
            reader = Reader(bytes: bytes, task: task)
        }

        /// Waits for the next event.
        ///
        /// - returns: The event, or `nil` when the server closed the stream.
        /// - throws: The transfer error, not mapped to an `ApiError`, or the cancellation of the task.
        ///   The connection closes.
        public mutating func next() async throws -> ServerSentEvent? {
            try await reader.next()
        }

        /// Waits for the next event and returns it on the caller's actor. Behaves as ``next()``.
        public mutating func next(isolation _: isolated any Actor?) async throws -> ServerSentEvent? {
            try await reader.next()
        }
    }

    /// Reads the bytes of a stream away from the caller's actor, which `URLSession.AsyncBytes` would
    /// leave and enter again for every byte.
    private struct Reader: Sendable {
        private var bytes: ResponseBodyBytes.AsyncIterator
        private let task: URLSessionDataTask
        private var parser = ServerSentEventParser()

        init(bytes: ResponseBodyBytes.AsyncIterator, task: URLSessionDataTask) {
            self.bytes = bytes
            self.task = task
        }

        mutating func next() async throws -> ServerSentEvent? {
            do {
                while let byte = try await bytes.next() {
                    if let event = parser.consume(byte) {
                        return event
                    }
                }
                return nil
            } catch {
                // A task cancelled before reading throws without closing the connection.
                task.cancel()
                throw error
            }
        }
    }
}

public extension HttpClient {

    /// Opens a server-sent events stream.
    ///
    /// The request is sent with an `Accept: text/event-stream` header, and never uses the local cache.
    /// On Apple platforms the method returns when the first byte of the body arrives, on Linux with the
    /// response headers. Iterate the result to receive events.
    ///
    /// The client does not reconnect when the stream ends. To resume, open a new stream and send
    /// the last received ``ServerSentEvent/id`` in a `Last-Event-ID` header.
    ///
    /// - parameter request: The request
    /// - returns: The events of the response body
    /// - throws: `ApiError.invalidStatusCode` for a status outside `200..<300`, and for `204`, with
    ///   which a server asks the client to stop reconnecting, `ApiError.responseDecodingFailed` when
    ///   the response is not `text/event-stream`, or the error from request construction or the transfer.
    func serverSentEvents(request: any URLRequestConvertible) async throws -> ServerSentEvents {
        var request = try request.buildRequest(baseUrl: nil, encoder: RoundTripSupport.makeJSONEncoder())
        request.setValue(ServerSentEvents.mimeType, forHTTPHeaderField: "Accept")
        // A cached response would repeat old events.
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let (bytes, response) = try await sessionOwner.responseBodyBytes(for: request)
        return try await ServerSentEvents(
            bytes: bytes,
            response: response,
            isValidStatus: { (200 ..< 300).contains($0) && $0 != 204 },
            invalidStatusError: .statusCode
        )
    }
}

/// Interprets an event stream byte by byte, as the WHATWG HTML specification describes.
struct ServerSentEventParser {
    private static let lineFeed = UInt8(ascii: "\n")
    private static let carriageReturn = UInt8(ascii: "\r")
    private static let colon = UInt8(ascii: ":")
    private static let space = UInt8(ascii: " ")
    private static let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]

    private var line: [UInt8] = []
    private var isFirstLine = true
    private var followsCarriageReturn = false

    private var data = ""
    private var eventType = ""
    private var lastEventID = ""
    private var reconnectionTime: Duration?

    /// Consumes one byte and returns the event it completes, if any.
    mutating func consume(_ byte: UInt8) -> ServerSentEvent? {
        switch byte {
            case Self.lineFeed:
                if followsCarriageReturn {
                    // The line feed of a CRLF pair. The carriage return already ended the line.
                    followsCarriageReturn = false
                    return nil
                }
                return endLine()
            case Self.carriageReturn:
                followsCarriageReturn = true
                return endLine()
            default:
                followsCarriageReturn = false
                line.append(byte)
                return nil
        }
    }

    private mutating func endLine() -> ServerSentEvent? {
        var bytes = line[...]
        line.removeAll(keepingCapacity: true)
        if isFirstLine {
            isFirstLine = false
            if bytes.starts(with: Self.byteOrderMark) {
                bytes = bytes.dropFirst(Self.byteOrderMark.count)
            }
        }
        return process(bytes)
    }

    private mutating func process(_ line: ArraySlice<UInt8>) -> ServerSentEvent? {
        if line.isEmpty {
            return dispatch()
        }

        if line.first == Self.colon {
            return nil
        }

        let field: ArraySlice<UInt8>
        var value: ArraySlice<UInt8>
        if let separator = line.firstIndex(of: Self.colon) {
            field = line[..<separator]
            value = line[line.index(after: separator)...]
            if value.first == Self.space {
                value = value.dropFirst()
            }
        } else {
            field = line
            value = []
        }

        switch Self.decode(field) {
            case "event":
                eventType = Self.decode(value)
            case "data":
                data += Self.decode(value)
                data += "\n"
            case "id":
                let id = Self.decode(value)
                if !id.contains("\u{0}") {
                    lastEventID = id
                }
            case "retry":
                if !value.isEmpty,
                   value.allSatisfy({ (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains($0) }),
                   let milliseconds = Int64(Self.decode(value)) {
                    reconnectionTime = .milliseconds(milliseconds)
                }
            default:
                break
        }
        return nil
    }

    /// Decodes UTF-8, replacing invalid sequences with U+FFFD as the specification requires.
    private static func decode(_ bytes: ArraySlice<UInt8>) -> String {
        // swiftlint:disable:next optional_data_string_conversion
        String(decoding: bytes, as: UTF8.self)
    }

    private mutating func dispatch() -> ServerSentEvent? {
        defer {
            data = ""
            eventType = ""
        }

        guard !data.isEmpty else {
            return nil
        }

        var payload = data
        payload.removeLast()
        return ServerSentEvent(
            event: eventType.isEmpty ? "message" : eventType,
            data: payload,
            id: lastEventID.isEmpty ? nil : lastEventID,
            retry: reconnectionTime
        )
    }
}
