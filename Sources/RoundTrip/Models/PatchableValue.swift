/// A dynamic enum meant to allow PATCH http calls
///
/// Use it for a property of a keyed container, optional or not: a property of a type with synthesized
/// `Codable`, or one that a hand-written conformance passes to `encode(_:forKey:)` or
/// `encodeIfPresent(_:forKey:)`. There, `.unmodified` leaves the key out.
///
/// Elsewhere the key cannot be left out, so encoding `.unmodified` throws `EncodingError.invalidValue`:
/// in an array, a dictionary, a single value container, or a generic type that holds the value.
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
    ///
    /// - throws: `EncodingError.invalidValue` for `.unmodified`, which only the keyed container overloads
    ///   below can leave out.
    public func encode(to encoder: any Encoder) throws {
        switch self {
            case .unmodified:
                throw EncodingError.invalidValue(
                    self,
                    .init(
                        codingPath: encoder.codingPath,
                        debugDescription: """
                        PatchableValue.unmodified can only be left out of a keyed container, as a property of its own type. \
                        It cannot be an element of an array or a dictionary, or be held by a generic type.
                        """
                    )
                )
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

    /// Encodes an optional patchable value, leaving the key out when the value is `nil` or `.unmodified`.
    ///
    /// Synthesized `Encodable` conformances call this overload for optional `PatchableValue` properties.
    mutating func encodeIfPresent(_ value: PatchableValue<some Any>?, forKey key: Key) throws {
        if let value {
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

    /// Decodes an optional patchable value: `nil` when the key is absent, `.deleted` for `null`.
    ///
    /// Synthesized `Decodable` conformances call this overload for optional `PatchableValue` properties.
    func decodeIfPresent<T>(_ type: PatchableValue<T>.Type, forKey key: Key) throws -> PatchableValue<T>? {
        guard contains(key) else {
            return nil
        }
        return try decode(type, forKey: key)
    }
}
