import Foundation
import RoundTrip
import Testing

struct PatchableValueContainerTests {
    @Test(arguments: [
        (PatchableValue<String>?.none, "{}"),
        (.unmodified, "{}"),
        (.deleted, #"{"name":null}"#),
        (.modified("Ada"), #"{"name":"Ada"}"#)
    ])
    func `leaves out an optional property and a hand written encodeIfPresent`(value: PatchableValue<String>?, json: String) throws {
        #expect(try encoded(OptionalPatch(name: value)) == json)
        #expect(try encoded(HandWrittenOptionalPatch(name: value)) == json)
    }

    @Test func `leaves out an unmodified value in a hand written encodeIfPresent`() throws {
        #expect(try encoded(HandWrittenPlainPatch(name: .unmodified)) == "{}")
        #expect(try encoded(HandWrittenPlainPatch(name: .deleted)) == #"{"name":null}"#)
    }

    @Test(arguments: [
        ("{}", PatchableValue<String>?.none),
        (#"{"name":null}"#, .deleted),
        (#"{"name":"Ada"}"#, .modified("Ada"))
    ])
    func `decodes an optional property`(json: String, value: PatchableValue<String>?) throws {
        let patch = try JSONDecoder().decode(OptionalPatch.self, from: Data(json.utf8))

        #expect(patch.name == value)
    }

    @Test func `refuses to encode an unmodified value where its key cannot be left out`() {
        expectUnmodifiedError([PatchableValue<String>.modified("a"), .unmodified], path: ["Index 1"])
        expectUnmodifiedError(["name": PatchableValue<String>.unmodified], path: ["name"])
        expectUnmodifiedError(Wrapper(value: PatchableValue<String>.unmodified), path: ["value"])
        expectUnmodifiedError(PatchableValue<String>.unmodified, path: [])
    }

    @Test func `encodes the other states where the key cannot be left out`() throws {
        let values: [PatchableValue<String>] = [.modified("a"), .deleted]

        #expect(try encoded(values) == #"["a",null]"#)
        #expect(try encoded(Wrapper(value: PatchableValue<String>.deleted)) == #"{"value":null}"#)
    }

    private func encoded(_ value: some Encodable) throws -> String? {
        try String(bytes: JSONEncoder().encode(value), encoding: .utf8)
    }

    private func expectUnmodifiedError(_ value: some Encodable, path: [String], sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(sourceLocation: sourceLocation) {
            _ = try JSONEncoder().encode(value)
        } throws: { error in
            guard case let .invalidValue(_, context) = error as? EncodingError else {
                return false
            }
            return context.codingPath.map(\.stringValue) == path && context.debugDescription.contains(".unmodified")
        }
    }
}

private struct OptionalPatch: Codable {
    var name: PatchableValue<String>?
}

private struct HandWrittenOptionalPatch: Encodable {
    enum CodingKeys: CodingKey {
        case name
    }

    var name: PatchableValue<String>?

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(name, forKey: .name)
    }
}

private struct HandWrittenPlainPatch: Encodable {
    enum CodingKeys: CodingKey {
        case name
    }

    var name: PatchableValue<String>

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(name, forKey: .name)
    }
}

private struct Wrapper<Value: Encodable>: Encodable {
    let value: Value
}
