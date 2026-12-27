/// A dynamic enum meant to allow PATCH http calls
///
public enum PatchableValue<T: Codable & Sendable>: Codable, Sendable {

    /// `unmodified` means that nothing is added to the JSON
    case unmodified

    /// `modified` means that the data is added to the JSON
    case modified(T)

    /// `deleted` means that `null` is added to the JSON
    case deleted

    /// Decodes the value from JSON:
    /// - If the value is `null`, returns `.deleted`
    /// - If a value exists, returns `.modified(value)`
    /// - Note: An absent key decodes as `.unmodified`, through the keyed container overload below.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .deleted
        } else {
            let value = try container.decode(T.self)
            self = .modified(value)
        }
    }

    /// Encoding method implementation that output
    /// the correct JSON.
    public func encode(to encoder: any Encoder) throws {
        switch self {
            case .unmodified:
                break
            case .deleted:
                var container = encoder.singleValueContainer()
                try container.encodeNil()
            case let .modified(value):
                var container = encoder.singleValueContainer()
                try container.encode(value)
        }
    }

    /// Return the actual value. May be nil
    public var value: T? {
        if case let Self.modified(value) = self {
            return value
        }
        return nil
    }

    /// Update the value
    public static func update(value: T?) -> PatchableValue<T> {
        if let value {
            return .modified(value)
        }
        return .deleted
    }

    /// Check if unmodified
    public var isUnmodified: Bool {
        if case Self.unmodified = self {
            return true
        }
        return false
    }
}

extension PatchableValue: Equatable where T: Equatable {}

extension PatchableValue: Hashable where T: Hashable {}

/// Synthesized `Encodable` conformances call this overload for `PatchableValue` properties.
public extension KeyedEncodingContainer {

    /// Encodes a patchable value, leaving the key out when the value is `.unmodified`.
    mutating func encode(_ value: PatchableValue<some Any>, forKey key: Key) throws {
        switch value {
            case .unmodified:
                break
            case .deleted:
                try encodeNil(forKey: key)
            case let .modified(value):
                try encode(value, forKey: key)
        }
    }
}

/// Synthesized `Decodable` conformances call this overload for `PatchableValue` properties.
public extension KeyedDecodingContainer {

    /// Decodes a patchable value, `.unmodified` when the key is absent.
    func decode<T>(_: PatchableValue<T>.Type, forKey key: Key) throws -> PatchableValue<T> {
        guard contains(key) else {
            return .unmodified
        }
        if try decodeNil(forKey: key) {
            return .deleted
        }
        return try .modified(decode(T.self, forKey: key))
    }
}
