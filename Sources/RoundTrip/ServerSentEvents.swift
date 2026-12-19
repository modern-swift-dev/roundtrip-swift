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
public struct ServerSentEvents: AsyncSequence {
    public typealias Element = ServerSentEvent
    public typealias Failure = any Error

    static let mimeType = "text/event-stream"

    private let bytes: URLSession.AsyncBytes

    init(bytes: URLSession.AsyncBytes) {
        self.bytes = bytes
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(bytes: bytes.makeAsyncIterator(), task: bytes.task)
    }

    /// Iterates the events of a stream.
    public struct AsyncIterator: AsyncIteratorProtocol {
        private var bytes: URLSession.AsyncBytes.AsyncIterator
        private let task: URLSessionDataTask
        private var parser = ServerSentEventParser()

        init(bytes: URLSession.AsyncBytes.AsyncIterator, task: URLSessionDataTask) {
            self.bytes = bytes
            self.task = task
        }

        public mutating func next() async throws -> ServerSentEvent? {
            try await next(isolation: nil)
        }

        public mutating func next(isolation actor: isolated (any Actor)?) async throws -> ServerSentEvent? {
            do {
                while let byte = try await bytes.next(isolation: actor) {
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
    /// The request is sent with an `Accept: text/event-stream` header. The method returns once
    /// the response headers arrive; iterate the result to receive events.
    ///
    /// The client does not reconnect when the stream ends. To resume, open a new stream and send
    /// the last received ``ServerSentEvent/id`` in a `Last-Event-ID` header.
    ///
    /// - parameter request: The request
    /// - returns: The events of the response body
    /// - throws: `ApiError.invalidStatusCode` for a status outside `200..<300`,
    ///   `ApiError.responseDecodingFailed` when the response is not `text/event-stream`, or the
    ///   error from request construction or the transfer.
    func serverSentEvents(request: any URLRequestConvertible) async throws -> ServerSentEvents {
        var request = try request.buildRequest(baseUrl: nil, encoder: RoundTripSupport.makeJSONEncoder())
        request.setValue(ServerSentEvents.mimeType, forHTTPHeaderField: "Accept")

        let (bytes, response) = try await currentSession().bytes(for: request)
        guard let response = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw URLError(.badServerResponse)
        }

        guard (200 ..< 300).contains(response.statusCode) else {
            bytes.task.cancel()
            throw ApiError.invalidStatusCode(response.statusCode)
        }

        guard response.mimeType?.lowercased() == ServerSentEvents.mimeType else {
            bytes.task.cancel()
            throw ApiError.responseDecodingFailed(nil, URLError(.cannotParseResponse))
        }

        return ServerSentEvents(bytes: bytes)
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
