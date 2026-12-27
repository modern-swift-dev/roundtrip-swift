import Foundation
import RoundTrip
import Testing

@Suite(.serialized) struct PatchableValueTests {

    // MARK: - Value Extraction Tests

    @Test func `value with modified`() {
        let patchable = PatchableValue<String>.modified("test")
        #expect(patchable.value == "test")
    }

    @Test func `value with unmodified`() {
        let patchable = PatchableValue<String>.unmodified
        #expect(patchable.value == nil)
    }

    @Test func `value with deleted`() {
        let patchable = PatchableValue<String>.deleted
        #expect(patchable.value == nil)
    }

    // MARK: - isUnmodified Tests

    @Test func `is unmodified with unmodified`() {
        let patchable = PatchableValue<String>.unmodified
        #expect(patchable.isUnmodified == true)
    }

    @Test func `is unmodified with modified`() {
        let patchable = PatchableValue<String>.modified("test")
        #expect(patchable.isUnmodified == false)
    }

    @Test func `is unmodified with deleted`() {
        let patchable = PatchableValue<String>.deleted
        #expect(patchable.isUnmodified == false)
    }

    // MARK: - Update Factory Tests

    @Test func `update with value`() {
        let patchable = PatchableValue<String>.update(value: "test")
        if case let .modified(value) = patchable {
            #expect(value == "test")
        } else {
            Issue.record("Expected modified case")
        }
    }

    @Test func `update with nil value`() {
        let patchable = PatchableValue<String>.update(value: nil)
        if case .deleted = patchable {
            // success
        } else {
            Issue.record("Expected deleted case")
        }
    }

    // MARK: - Encoding Tests

    @Test func `encode unmodified`() throws {
        struct TestStruct: Codable {
            let name: PatchableValue<String>
        }

        let test = TestStruct(name: .unmodified)
        let encoder = JSONEncoder()
        let data = try encoder.encode(test)
        let json = try #require(String(data: data, encoding: .utf8))

        #expect(json == "{}")
    }

    @Test func `encode modified date uses encoder strategy`() throws {
        struct TestStruct: Codable {
            let date: PatchableValue<Date>
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let date = Date(timeIntervalSince1970: 0)
        let keyed = try encoder.encode(TestStruct(date: .modified(date)))
        let unkeyed = try encoder.encode([PatchableValue.modified(date)])

        #expect(String(data: keyed, encoding: .utf8) == #"{"date":"1970-01-01T00:00:00Z"}"#)
        #expect(String(data: unkeyed, encoding: .utf8) == #"["1970-01-01T00:00:00Z"]"#)
    }

    @Test func `encode modified`() throws {
        struct TestStruct: Codable {
            let name: PatchableValue<String>
        }

        let test = TestStruct(name: .modified("John"))
        let encoder = JSONEncoder()
        let data = try encoder.encode(test)
        let json = try #require(String(data: data, encoding: .utf8))

        #expect(json.contains("John"))
    }

    @Test func `encode deleted`() throws {
        struct TestStruct: Codable {
            let name: PatchableValue<String>
        }

        let test = TestStruct(name: .deleted)
        let encoder = JSONEncoder()
        let data = try encoder.encode(test)
        let json = try #require(String(data: data, encoding: .utf8))

        #expect(json.contains("null"))
    }

    // MARK: - Decoding Tests

    @Test func `decode value returns modified`() throws {
        struct TestStruct: Codable {
            let name: PatchableValue<String>
        }

        let json = Data(#"{"name": "John"}"#.utf8)
        let decoder = JSONDecoder()
        let result = try decoder.decode(TestStruct.self, from: json)

        #expect(result.name.value == "John")
        #expect(result.name.isUnmodified == false)
    }

    @Test func `decode null returns deleted`() throws {
        struct TestStruct: Codable {
            let name: PatchableValue<String>
        }

        let json = Data(#"{"name": null}"#.utf8)
        let decoder = JSONDecoder()
        let result = try decoder.decode(TestStruct.self, from: json)

        #expect(result.name.value == nil)
        #expect(result.name.isUnmodified == false)
        if case .deleted = result.name {
            // success
        } else {
            Issue.record("Expected deleted case")
        }
    }

    @Test func `decode absent key returns unmodified`() throws {
        struct TestStruct: Codable {
            let name: PatchableValue<String>
        }

        let result = try JSONDecoder().decode(TestStruct.self, from: Data("{}".utf8))

        #expect(result.name.isUnmodified)
    }

    // MARK: - Complex Type Tests

    @Test func `patchable with int type`() {
        let patchable = PatchableValue<Int>.modified(42)
        #expect(patchable.value == 42)
    }

    @Test func `patchable with optional nested type`() {
        struct Nested: Codable, Equatable {
            let id: Int
            let name: String
        }

        let nested = Nested(id: 1, name: "Test")
        let patchable = PatchableValue<Nested>.modified(nested)
        #expect(patchable.value == nested)
    }

    @Test func `encode modified with complex type`() throws {
        struct Nested: Codable, Equatable {
            let id: Int
        }

        struct TestStruct: Codable {
            let data: PatchableValue<Nested>
        }

        let test = TestStruct(data: .modified(Nested(id: 123)))
        let encoder = JSONEncoder()
        let data = try encoder.encode(test)
        let json = try #require(String(data: data, encoding: .utf8))

        #expect(json.contains("123"))
    }

    // MARK: - Equality

    @Test func `compares states and values`() {
        #expect(PatchableValue.modified("a") == .modified("a"))
        #expect(PatchableValue.modified("a") != .modified("b"))
        #expect(PatchableValue<String>.unmodified == .unmodified)
        #expect(PatchableValue<String>.unmodified != .deleted)
        #expect(PatchableValue<String>.deleted == .deleted)
    }

    @Test func `hashes states and values`() {
        let values: Set<PatchableValue<Int>> = [.modified(1), .modified(1), .modified(2), .deleted, .deleted, .unmodified]
        #expect(values.count == 4)
    }
}
