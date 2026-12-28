import Foundation
import RoundTrip
import Testing
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@Suite(.serialized) struct FormEncodableTests {

    // MARK: - String Tests

    @Test func `string form encodable`() {
        let value = "hello"
        #expect(value.formEncodableValue() == "hello")
    }

    @Test func `empty string form encodable`() {
        let value = ""
        #expect(value.formEncodableValue() == "")
    }

    // MARK: - Int Tests

    @Test func `int form encodable`() {
        let value = 42
        #expect(value.formEncodableValue() == "42")
    }

    @Test func `negative int form encodable`() {
        let value: Int = -42
        #expect(value.formEncodableValue() == "-42")
    }

    @Test func `int8 form encodable`() {
        let value: Int8 = 127
        #expect(value.formEncodableValue() == "127")
    }

    @Test func `int16 form encodable`() {
        let value: Int16 = 32767
        #expect(value.formEncodableValue() == "32767")
    }

    @Test func `int32 form encodable`() {
        let value: Int32 = 2_147_483_647
        #expect(value.formEncodableValue() == "2147483647")
    }

    @Test func `int64 form encodable`() {
        let value: Int64 = 9_223_372_036_854_775_807
        #expect(value.formEncodableValue() == "9223372036854775807")
    }

    // MARK: - UInt Tests

    @Test func `uint form encodable`() {
        let value: UInt = 42
        #expect(value.formEncodableValue() == "42")
    }

    @Test func `uint8 form encodable`() {
        let value: UInt8 = 255
        #expect(value.formEncodableValue() == "255")
    }

    @Test func `uint16 form encodable`() {
        let value: UInt16 = 65535
        #expect(value.formEncodableValue() == "65535")
    }

    @Test func `uint32 form encodable`() {
        let value: UInt32 = 4_294_967_295
        #expect(value.formEncodableValue() == "4294967295")
    }

    @Test func `uint64 form encodable`() {
        let value: UInt64 = 18_446_744_073_709_551_615
        #expect(value.formEncodableValue() == "18446744073709551615")
    }

    // MARK: - Float Tests

    @Test func `float form encodable`() {
        let value: Float = 3.14
        let result = value.formEncodableValue()
        #expect(result.hasPrefix("3.14"))
    }

    @Test func `float negative form encodable`() {
        let value: Float = -3.14
        let result = value.formEncodableValue()
        #expect(result.hasPrefix("-3.14"))
    }

    @Test func `float whole number form encodable`() {
        let value: Float = 42.0
        #expect(value.formEncodableValue() == "42")
    }

    // MARK: - Double Tests

    @Test func `double form encodable`() {
        let value = 3.14159265359
        #expect(value.formEncodableValue() == "3.14159265359")
    }

    @Test(arguments: [
        (45.5088879, "45.5088879"),
        (0.000_000_12, "0.00000012"),
        (0.000_123_4, "0.0001234"),
        (1_234_567.891, "1234567.891"),
        (1e16, "10000000000000000"),
        (1.25e20, "125000000000000000000"),
        (0.1 + 0.2, "0.30000000000000004"),
        (-1.5e-7, "-0.00000015"),
        (0, "0"),
        (Double.infinity, "Infinity"),
        (-Double.infinity, "-Infinity"),
        (Double.nan, "NaN")
    ]) func `double keeps precision without exponent or grouping`(value: Double, expected: String) {
        #expect(value.formEncodableValue() == expected)
    }

    @Test(arguments: [
        Double.greatestFiniteMagnitude, .leastNonzeroMagnitude, .leastNormalMagnitude, .pi, -1 / 3, 9_007_199_254_740_992, 123_456.789e15
    ]) func `double reads back as the same value`(value: Double) {
        let encoded = value.formEncodableValue()
        #expect(Double(encoded) == value)
        #expect(!encoded.contains("e"))
    }

    @Test func `float keeps its own precision`() {
        #expect(Float(45.5088879).formEncodableValue() == "45.50889")
        #expect(Float(1.2e-7).formEncodableValue() == "0.00000012")
    }

    @Test func `double negative form encodable`() {
        let value: Double = -3.14
        #expect(value.formEncodableValue() == "-3.14")
    }

    @Test func `double whole number form encodable`() {
        let value = 42.0
        #expect(value.formEncodableValue() == "42")
    }

    // MARK: - Bool Tests

    @Test func `bool true form encodable`() {
        let value = true
        #expect(value.formEncodableValue() == "true")
    }

    @Test func `bool false form encodable`() {
        let value = false
        #expect(value.formEncodableValue() == "false")
    }

    // MARK: - Data Tests

    @Test func `data form encodable`() throws {
        let data = try #require("hello".data(using: .utf8))
        let result = data.formEncodableValue()
        #expect(result == data.base64EncodedString())
    }

    @Test func `empty data form encodable`() {
        let data = Data()
        let result = data.formEncodableValue()
        #expect(result == "")
    }

    // MARK: - Date Tests

    @Test func `date form encodable`() {
        #expect(Date(timeIntervalSince1970: 1_738_333_800).formEncodableValue() == "2025-01-31T14:30:00Z")
    }

    @Test func `sends a date with its time zone in queries and forms`() throws {
        let date = Date(timeIntervalSince1970: 1_738_333_800)
        let request = try #require(URLRequestBuilder()
            .setHost("example.com")
            .setMethod(.post)
            .addQueryParam(name: "from", value: date)
            .addQueryParams([.init(name: "to", value: date)])
            .setBody(formEncoded: [.init(name: "at", value: date)])
            .build())

        #expect(request.url?.query(percentEncoded: true) == "from=2025-01-31T14%3A30%3A00Z&to=2025-01-31T14%3A30%3A00Z")
        #expect(request.httpBody == Data("at=2025-01-31T14:30:00Z".utf8))
    }

    @Test func `the library reads back the date it sends`() throws {
        let date = Date(timeIntervalSince1970: 1_738_333_800)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601WithOptionalFraction
        let json = try JSONEncoder().encode(date.formEncodableValue())

        #expect(try decoder.decode(Date.self, from: json) == date)
    }

    // MARK: - FormParameter Tests

    @Test func `form parameter to item`() {
        let param = URLRequestBuilder.FormParameter(name: "key", value: "value")
        let item = param.toItem()
        #expect(item.name == "key")
        #expect(item.value == "value")
    }

    @Test func `form parameters to items`() {
        let params: [URLRequestBuilder.FormParameter] = [
            .init(name: "key1", value: "value1"),
            .init(name: "key2", value: "value2")
        ]
        let items = params.toItems()
        #expect(items.count == 2)
        #expect(items[0].name == "key1")
        #expect(items[1].name == "key2")
    }

    @Test func `form parameters to body`() throws {
        let params: [URLRequestBuilder.FormParameter] = [
            .init(name: "key1", value: "value1"),
            .init(name: "key2", value: "value2")
        ]
        let body = try #require(params.toBody())
        let bodyString = try #require(String(data: body, encoding: .utf8))
        #expect(bodyString.contains("key1=value1"))
        #expect(bodyString.contains("key2=value2"))
    }

    @Test func `form parameters preserve plus signs and reserved characters`() throws {
        let name = "email+label &=%"
        let value = "a+b@example.com &=% é"
        let params: [URLRequestBuilder.FormParameter] = [.init(name: name, value: value)]
        let body = try #require(params.toBody())
        let encoded = try #require(String(data: body, encoding: .utf8))
        #expect(!encoded.contains("+"))
        #expect(encoded.contains("%2B"))

        let fields = encoded.split(separator: "&")
        #expect(fields.count == 1)
        let pair = try #require(fields.first).split(separator: "=", omittingEmptySubsequences: false)
        #expect(pair.count == 2)
        let decoded = pair.map {
            String($0).replacingOccurrences(of: "+", with: " ").removingPercentEncoding
        }
        #expect(decoded == [name, value])
    }

    @Test func `empty form parameters to body`() {
        let params: [URLRequestBuilder.FormParameter] = []
        let body = params.toBody()
        #expect(body == nil)
    }
}
