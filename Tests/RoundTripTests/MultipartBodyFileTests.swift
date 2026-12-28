import Foundation
import RoundTrip
import Testing
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
#if canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

struct MultipartBodyFileTests {
    @Test(arguments: [(10, 1000), (1000, 10), (0, 100_000)])
    func `sends a file whose size changed since its URL was read`(before: Int, after: Int) async throws {
        try await withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("log.txt")
            try Data(repeating: 65, count: before).write(to: file)
            #expect(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == before)

            let content = payload(count: after)
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: content)
            try handle.close()

            // A new task has no run loop, so nothing clears the values that `URL` cached.
            let built = try builtBody(adding: file)
            #expect(built.bytes == expectedBody(content))
            #expect(built.size == UInt64(built.bytes.count))
        }
    }

    @Test func `sends the content of a symlinked file`() async throws {
        try await withTemporaryDirectory { directory in
            let content = payload(count: 100_000)
            let target = directory.appendingPathComponent("target.bin")
            try content.write(to: target)
            let link = directory.appendingPathComponent("link.bin")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            let linkToLink = directory.appendingPathComponent("link-to-link.bin")
            try FileManager.default.createSymbolicLink(atPath: linkToLink.path, withDestinationPath: "link.bin")

            for file in [link, linkToLink] {
                #expect(try builtBody(adding: file).bytes == expectedBody(content))
            }
        }
    }

    @Test func `reports the size of the body on disk after its URL was read`() throws {
        let builder = try #require(try MultipartBody.Builder("Boundary"))
        builder.addBinaryPart("file", data: Data("first".utf8))
        let url = builder.url
        _ = try url.resourceValues(forKeys: [.fileSizeKey])
        builder.addBinaryPart("file", data: payload(count: 100_000))

        let body = try builder.build()
        defer { body.cleanup() }

        #expect(body.size == UInt64(try Data(contentsOf: body.url).count))
    }

    @Test(arguments: [UnreadableFile.directory, .symlinkToDirectory, .brokenSymlink, .characterDevice, .namedPipe, .withoutReadPermission])
    func `build throws for a file that is not a readable regular file`(kind: UnreadableFile) async throws {
        // The superuser reads files whatever their permissions are.
        guard kind != .withoutReadPermission || getuid() != 0 else {
            return
        }
        try await withTemporaryDirectory { directory in
            let file = try kind.make(in: directory)
            let builder = try #require(try MultipartBody.Builder("Boundary"))
            builder.addBinaryPart("file", fileName: "file.bin", file: file)

            #expect(throws: (any Error).self) { _ = try builder.build() }
            #expect(!FileManager.default.fileExists(atPath: builder.url.path))
        }
    }

    private func withTemporaryDirectory(_ body: @Sendable @escaping (URL) throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("multipart-files-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await Task.detached { try body(directory) }.value
    }

    private func payload(count: Int) -> Data {
        Data((0 ..< count).map { UInt8($0 % 251) })
    }

    private func builtBody(adding file: URL) throws -> (bytes: Data, size: UInt64?) {
        let builder = try #require(try MultipartBody.Builder("Boundary"))
        builder.addBinaryPart("file", fileName: "file.bin", file: file)
        let body = try builder.build()
        defer { body.cleanup() }
        return (try Data(contentsOf: body.url), body.size)
    }

    private func expectedBody(_ content: Data) -> Data {
        var expected = Data("\r\n--Boundary\r\nContent-Disposition: form-data; name=\"file\"; filename=\"file.bin\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        expected.append(content)
        expected.append(Data("\r\n--Boundary--\r\n".utf8))
        return expected
    }
}

enum UnreadableFile {
    case directory
    case symlinkToDirectory
    case brokenSymlink
    case characterDevice
    case namedPipe
    case withoutReadPermission

    func make(in directory: URL) throws -> URL {
        let file = directory.appendingPathComponent("item")
        switch self {
            case .directory:
                try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
            case .symlinkToDirectory:
                try FileManager.default.createSymbolicLink(at: file, withDestinationURL: directory)
            case .brokenSymlink:
                try FileManager.default.createSymbolicLink(at: file, withDestinationURL: directory.appendingPathComponent("missing"))
            case .characterDevice:
                return URL(fileURLWithPath: "/dev/null")
            case .namedPipe:
                try #require(mkfifo(file.path, 0o600) == 0)
            case .withoutReadPermission:
                try Data("secret".utf8).write(to: file)
                try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        }
        return file
    }
}
