import Foundation
import RoundTrip
import Testing
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@Suite(.serialized) struct MultipartBodyTests {

    // MARK: - Part Initialization Tests

    @Test func `part init with form data`() {
        let params: [URLRequestBuilder.FormParameter] = [
            .init(name: "key", value: "value")
        ]
        let part = MultipartBody.Part(name: "field", formData: params)
        #expect(part.name == "field")
    }

    @Test func `part init with file name and data`() throws {
        let data = try #require("test data".data(using: .utf8))
        let part = MultipartBody.Part(name: "file", fileName: "test.txt", mimeType: URLRequestBuilder.MimeType.text.rawValue, data: data)
        #expect(part.name == "file")
        #expect(part.fileName == "test.txt")
    }

    @Test func `part init with file URL`() throws {
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("multipart-test-\(UUID()).txt")
        try "test content".write(to: tempFile, atomically: true, encoding: .utf8)
        defer {
            do {
                try FileManager.default.removeItem(at: tempFile)
            } catch {
                Issue.record("Failed to remove temporary file: \(error)")
            }
        }

        let part = MultipartBody.Part(name: "file", fileName: "test.txt", mimeType: URLRequestBuilder.MimeType.text.rawValue, fileURL: tempFile)
        #expect(part.name == "file")
        #expect(part.fileName == "test.txt")
    }

    @Test func `part init with encodable`() throws {
        struct TestData: Codable {
            let value: Int
        }

        let part = try MultipartBody.Part(name: "data", fileName: "test.json", encodable: TestData(value: 42), encoder: JSONEncoder())
        #expect(part.name == "data")
    }

    @Test func `part init with text`() {
        let part = MultipartBody.Part(name: "text", text: "hello world")
        #expect(part.name == "text")
    }

    @Test func `part is sendable`() {
        func requireSendable(_: (some Sendable).Type) {}

        requireSendable(MultipartBody.Part.self)
    }

    // MARK: - Builder Tests

    @Test func `builder creates body`() throws {
        guard let builder = try MultipartBody.Builder() else {
            Issue.record("Failed to create builder")
            return
        }

        builder.addPart(name: "field", part: MultipartBody.Part(name: "field", text: "value"))

        let body = try builder.build()
        _ = body.url // URL is non-optional
        body.cleanup()
    }

    @Test func `builder writes a valid text field disposition`() throws {
        guard let builder = try MultipartBody.Builder("Boundary") else {
            Issue.record("Failed to create builder")
            return
        }
        builder.addPart(name: "answers", part: .init(name: "answers", text: "[]"))

        let body = try builder.build()
        defer { body.cleanup() }

        let content = try String(contentsOf: body.url, encoding: .utf8)
        #expect(content.contains("Content-Disposition: form-data; name=\"answers\"\r\n"))
    }

    @Test func `builder adds binary part from data`() throws {
        let data = try #require("binary content".data(using: .utf8))

        guard let builder = try MultipartBody.Builder() else {
            Issue.record("Failed to create builder")
            return
        }

        builder.addBinaryPart("file", fileName: "test.bin", mimeType: URLRequestBuilder.MimeType.binary.rawValue, data: data)

        let body = try builder.build()
        #expect((body.size ?? 0) > 0)
        body.cleanup()
    }

    @Test func `builder adds binary part from file`() throws {
        let tempDir = FileManager.default.temporaryDirectory
        let sourceFile = tempDir.appendingPathComponent("source-multipart-\(UUID()).txt")
        try "source content".write(to: sourceFile, atomically: true, encoding: .utf8)
        defer {
            do {
                try FileManager.default.removeItem(at: sourceFile)
            } catch {
                Issue.record("Failed to remove temporary file: \(error)")
            }
        }

        guard let builder = try MultipartBody.Builder() else {
            Issue.record("Failed to create builder")
            return
        }

        builder.addBinaryPart("file", fileName: "uploaded.txt", mimeType: URLRequestBuilder.MimeType.text.rawValue, file: sourceFile)

        let body = try builder.build()
        #expect((body.size ?? 0) > 0)
        body.cleanup()
    }

    @Test func `builder adds json part`() throws {
        struct TestPayload: Codable {
            let id: Int
            let name: String
        }

        let payload = TestPayload(id: 1, name: "test")

        guard let builder = try MultipartBody.Builder() else {
            Issue.record("Failed to create builder")
            return
        }

        builder.addJsonPart("payload", data: payload, encoder: JSONEncoder())

        let body = try builder.build()
        #expect((body.size ?? 0) > 0)
        body.cleanup()
    }

    @Test func `builder adds form encoded part`() throws {
        guard let builder = try MultipartBody.Builder() else {
            Issue.record("Failed to create builder")
            return
        }

        builder.addFormEncodedPart("form", data: [
            URLRequestBuilder.FormParameter(name: "key1", value: "value1"),
            URLRequestBuilder.FormParameter(name: "key2", value: "value2")
        ])

        let body = try builder.build()
        #expect((body.size ?? 0) > 0)
        body.cleanup()
    }

    @Test func `builder with multiple parts`() throws {
        guard let builder = try MultipartBody.Builder() else {
            Issue.record("Failed to create builder")
            return
        }

        let binaryData = try #require("data".data(using: .utf8))
        builder
            .addPart(name: "text", part: .init(name: "text", text: "hello"))
            .addBinaryPart("binary", mimeType: URLRequestBuilder.MimeType.binary.rawValue, data: binaryData)

        let body = try builder.build()
        #expect((body.size ?? 0) > 0)
        #expect(body.contentType.contains("multipart/form-data"))
        body.cleanup()
    }

    @Test func `builder escapes header names and filenames`() throws {
        let data = try #require("payload".data(using: .utf8))

        guard let builder = try MultipartBody.Builder("Boundary") else {
            Issue.record("Failed to create builder")
            return
        }

        builder.addBinaryPart("field\"\r\n\\name", fileName: "file\"\r\n\\name.txt", mimeType: URLRequestBuilder.MimeType.text.rawValue, data: data)

        let body = try builder.build()
        defer { body.cleanup() }

        let content = try String(contentsOf: body.url, encoding: .utf8)
        #expect(content.contains(#"name="field\"\\name""#))
        #expect(content.contains(#"filename="file\"\\name.txt""#))
        #expect(!content.contains("field\"\r\n"))
        #expect(!content.contains("file\"\r\n"))
    }

    @Test func `builder build twice throws`() throws {
        guard let builder = try MultipartBody.Builder() else {
            Issue.record("Failed to create builder")
            return
        }

        builder.addPart(name: "field", part: .init(name: "field", text: "value"))

        let body = try builder.build()
        defer { body.cleanup() }

        #expect(throws: CocoaError.self) {
            _ = try builder.build()
        }
    }

    @Test func `builder ignores empty binary name and filename`() throws {
        let data = try #require("payload".data(using: .utf8))

        guard let builder = try MultipartBody.Builder("Boundary") else {
            Issue.record("Failed to create builder")
            return
        }

        builder
            .addBinaryPart("", fileName: "file.txt", mimeType: URLRequestBuilder.MimeType.text.rawValue, data: data)
            .addBinaryPart("file", fileName: "", mimeType: URLRequestBuilder.MimeType.text.rawValue, data: data)
            .addBinaryPart("", mimeType: URLRequestBuilder.MimeType.text.rawValue, data: data)

        let body = try builder.build()
        defer { body.cleanup() }

        let content = try String(contentsOf: body.url, encoding: .utf8)
        #expect(!content.contains("payload"))
        #expect(!content.contains("Content-Disposition"))
    }

    @Test func `build throws for missing file`() throws {
        let missingFile = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID()).txt")
        let builder = try #require(try MultipartBody.Builder("Boundary"))

        builder
            .addPart(name: "field", part: .init(name: "field", text: "value"))
            .addBinaryPart("file", fileName: "missing.txt", mimeType: URLRequestBuilder.MimeType.text.rawValue, file: missingFile)

        #expect {
            _ = try builder.build()
        } throws: { error in
            guard case let .fileNotFound(url) = error as? ApiError else {
                return false
            }
            return url == missingFile
        }
        #expect(!FileManager.default.fileExists(atPath: builder.url.path))
    }

    @Test func `build throws for part that cannot be encoded`() throws {
        let builder = try #require(try MultipartBody.Builder("Boundary"))

        builder.addJsonPart("number", data: [Double.nan])

        #expect(throws: EncodingError.self) { _ = try builder.build() }
    }

    @Test func `build throws for part without content`() throws {
        var part = MultipartBody.Part(name: "image", data: Data())
        part.data = nil
        let builder = try #require(try MultipartBody.Builder("Boundary"))

        builder.addPart(name: "image", part: part)

        #expect(throws: ApiError.self) { _ = try builder.build() }
    }

    @Test func `builder leaves out empty form`() throws {
        let builder = try #require(try MultipartBody.Builder("Boundary"))

        builder.addPart(name: "form", part: .init(name: "form", formData: []))

        let body = try builder.build()
        defer { body.cleanup() }
        #expect(try String(contentsOf: body.url, encoding: .utf8) == "\r\n--Boundary--\r\n")
    }

    @Test func `add part uses file URL default filename`() throws {
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("multipart-default-\(UUID()).txt")
        try "source content".write(to: tempFile, atomically: true, encoding: .utf8)
        defer {
            do {
                try FileManager.default.removeItem(at: tempFile)
            } catch {
                Issue.record("Failed to remove temporary file: \(error)")
            }
        }

        guard let builder = try MultipartBody.Builder("Boundary") else {
            Issue.record("Failed to create builder")
            return
        }

        builder.addPart(name: "file", part: .init(name: "file", fileURL: tempFile))

        let body = try builder.build()
        defer { body.cleanup() }

        let content = try String(contentsOf: body.url, encoding: .utf8)
        #expect(content.contains(#"filename="\#(tempFile.lastPathComponent)""#))
        #expect(content.contains("source content"))
    }

    // MARK: - MultipartBody Tests

    @Test func `body apply to URL request`() throws {
        guard let builder = try MultipartBody.Builder() else {
            Issue.record("Failed to create builder")
            return
        }

        builder.addPart(name: "field", part: .init(name: "field", text: "value"))

        let body = try builder.build()
        defer { body.cleanup() }

        let url = try #require(URL(string: "https://example.com"))
        var request = URLRequest(url: url)
        request = body.apply(request)

        #expect(request.value(forHTTPHeaderField: "Content-Type")?.contains("multipart/form-data") == true)
        #expect(request.value(forHTTPHeaderField: "Content-Length") != nil)
    }

    @Test func `body apply to builder`() throws {
        guard let builder = try MultipartBody.Builder() else {
            Issue.record("Failed to create builder")
            return
        }

        builder.addPart(name: "field", part: .init(name: "field", text: "value"))

        let body = try builder.build()
        defer { body.cleanup() }

        let requestBuilder = URLRequestBuilder()
            .setHost("example.com")
            .setMethod(.post)

        body.apply(requestBuilder)

        let request = try #require(requestBuilder.build())
        #expect(request.value(forHTTPHeaderField: "Content-Type")?.contains("multipart/form-data") == true)
    }

    @Test func `body cleanup`() throws {
        guard let builder = try MultipartBody.Builder() else {
            Issue.record("Failed to create builder")
            return
        }

        builder.addPart(name: "field", part: .init(name: "field", text: "value"))

        let body = try builder.build()
        let fileURL = body.url

        #expect(FileManager.default.fileExists(atPath: fileURL.path))

        body.cleanup()

        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }
}
