import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
#if canImport(UIKit)
    import UIKit
#endif

public extension MultipartBody {

    /// One part of a multipart body, added with ``MultipartBody/Builder/addPart(name:part:)``.
    struct Part: Sendable {
        /// The form field name. `addPart(name:part:)` writes its own `name` argument, not this value.
        public var name: String
        /// The file name sent in `Content-Disposition`. When `nil`, a part with ``data`` sends none,
        /// and a part with ``fileURL`` sends the name of that file.
        public var fileName: String?
        /// The `Content-Type` of the part. It is not guessed from the file name.
        public var mimeType: String = "application/octet-stream"
        /// The content held in memory. Set this or ``fileURL``: a builder writes both when both are set.
        public var data: Data?
        /// The file that holds the content. A builder reads it when the part is added.
        public var fileURL: URL?

        /// Creates an `application/x-www-form-urlencoded` part. An empty `formData` gives a part without content.
        public init(name: String, formData: [URLRequestBuilder.FormParameter]) {
            self.name = name
            mimeType = "application/x-www-form-urlencoded"
            data = formData.toBody()
        }

        /// Creates a part from data in memory.
        public init(name: String, fileName: String? = nil, mimeType: String = URLRequestBuilder.MimeType.binary.rawValue, data: Data) {
            self.name = name
            self.fileName = fileName
            self.mimeType = mimeType
            self.data = data
        }

        /// Creates a part from a file. `fileName` defaults to the name of the file.
        ///
        /// The file is not read here. When it is missing as the part is added to a builder,
        /// ``MultipartBody/Builder/build()`` throws.
        public init(name: String, fileName: String? = nil, mimeType: String = URLRequestBuilder.MimeType.binary.rawValue, fileURL: URL) {
            self.name = name
            self.fileName = fileName ?? fileURL.lastPathComponent
            self.mimeType = mimeType
            self.fileURL = fileURL
        }

        /// Creates an `application/json` part by encoding a value immediately.
        ///
        /// - throws: The error of `encoder`.
        public init(
            name: String,
            fileName: String? = nil,
            encodable: some Encodable,
            encoder: JSONEncoder = RoundTripSupport.makeJSONEncoder()
        ) throws {
            self.name = name
            self.fileName = fileName
            mimeType = URLRequestBuilder.MimeType.json.rawValue
            data = try encoder.encode(encodable)
        }

        #if canImport(UIKit)
            /// Creates a JPEG part.
            ///
            /// - parameter name: The form field name
            /// - parameter fileName: Defaults to a random name with a `jpeg` extension
            /// - parameter jpeg: The image. When it cannot be encoded, the part has no content and
            ///   `build()` throws.
            /// - parameter compression: The quality, from 0.0 (smallest) to 1.0 (best)
            public init(
                name: String,
                fileName: String? = nil,
                jpeg: UIImage,
                compression: CGFloat = 1.0
            ) {
                self.name = name
                self.fileName = fileName ?? "\(UUID().uuidString).jpeg"
                mimeType = URLRequestBuilder.MimeType.jpeg.rawValue
                data = jpeg.jpegData(compressionQuality: compression)
            }

            /// Creates a PNG part.
            ///
            /// - parameter name: The form field name
            /// - parameter fileName: Defaults to a random name with a `png` extension
            /// - parameter png: The image. When it cannot be encoded, the part has no content and
            ///   `build()` throws.
            public init(
                name: String,
                fileName: String? = nil,
                png: UIImage
            ) {
                self.name = name
                self.fileName = fileName ?? "\(UUID().uuidString).png"
                mimeType = URLRequestBuilder.MimeType.png.rawValue
                data = png.pngData()
            }
        #endif

        /// Creates a `text/plain` part that holds `text` as UTF-8.
        public init(name: String, text: String) {
            self.name = name
            mimeType = URLRequestBuilder.MimeType.text.rawValue
            data = text.data(using: .utf8)
        }
    }

    /// A builder class to build a multipart body
    class Builder {

        private static let crlf = "\r\n"

        /// The Binary Stream
        private var data: OutputStream

        /// Boundary
        public let boundary: String

        /// The File URL
        public let url: URL

        /// Closed or not?
        private var closed: Bool = false

        /// The first error, from writing the body or from a part that could not be added.
        /// ``build()`` throws it instead of returning a body without the part.
        private var firstError: any Error?

        /// The initializer
        /// - parameter boundary: The multipart boundary.
        /// - throws: This initializer currently does not throw an error.
        public convenience init?(_ boundary: String = UUID().uuidString) throws {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)").appendingPathExtension("mpbody")
            guard let data = OutputStream(url: url, append: false) else {
                return nil
            }
            self.init(boundary: boundary, url: url, outputStream: data)
        }

        init(boundary: String, url: URL, outputStream: OutputStream) {
            self.boundary = boundary
            self.url = url
            data = outputStream
            data.open()
        }

        deinit {
            if !closed {
                data.close()
                do {
                    try FileManager.default.removeItem(at: url)
                } catch {
                    RoundTripSupport.log(error)
                }
            }
        }

        /// Add a part
        /// - parameter name: The name of the body part
        /// - parameter part: The individual part
        /// - returns: self
        @discardableResult public func addPart(name: String, part: Part) -> MultipartBody.Builder {
            // A form without parameters has no data. Any other part without content could not be encoded.
            if part.data == nil, part.fileURL == nil, part.mimeType != URLRequestBuilder.MimeType.formEncoded.rawValue {
                fail(ApiError.requestEncodingFailed)
            }

            if let data = part.data, let fileName = part.fileName {
                addBinaryPart(name, fileName: fileName, mimeType: part.mimeType, data: data)
            } else if let data = part.data {
                addBinaryPart(name, mimeType: part.mimeType, data: data)
            }

            if let url = part.fileURL, let fileName = part.fileName {
                addBinaryPart(name, fileName: fileName, mimeType: part.mimeType, file: url)
            } else if let url = part.fileURL {
                addBinaryPart(name, fileName: url.lastPathComponent, mimeType: part.mimeType, file: url)
            }

            return self
        }

        /// Records why a part could not be added, for ``build()`` to throw.
        private func fail(_ error: any Error) {
            guard !closed, firstError == nil else {
                return
            }
            firstError = error
        }

        /// The current size of the regular file at `url`, or at the target of a symlink.
        ///
        /// `URL` caches its resource values, and the attributes of a symlink describe the link, so neither
        /// gives the number of bytes to copy.
        private static func sizeOfRegularFile(at url: URL) throws -> UInt64 {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber else {
                throw CocoaError(.fileReadUnknown)
            }
            return size.uint64Value
        }

        /// Add a binary payload
        ///
        /// The whole file is copied, as it is now. A symlink is followed.
        /// ``build()`` throws when the file is missing, cannot be read or is not a regular file.
        /// - parameter name: The name of the body part
        /// - parameter fileName: The filename
        /// - parameter mimeType: The mime type
        /// - parameter file: The File URL
        /// - returns: self
        @discardableResult public func addBinaryPart(
            _ name: String,
            fileName: String,
            mimeType: String = URLRequestBuilder.MimeType.binary.rawValue,
            file: URL
        ) -> MultipartBody.Builder {
            guard !closed, firstError == nil else {
                return self
            }
            guard file.isFileURL, FileManager.default.fileExists(atPath: file.path) else {
                fail(ApiError.fileNotFound(file))
                return self
            }
            let fileSize: UInt64
            do {
                fileSize = try Self.sizeOfRegularFile(at: file)
            } catch {
                fail(error)
                return self
            }
            guard let input = InputStream(url: file) else {
                fail(CocoaError(.fileReadUnknown))
                return self
            }
            input.open()
            defer { input.close() }
            if let error = input.currentError {
                fail(error)
                return self
            }
            writeBodyPartHeader(name: name, fileName: fileName, mimeType: mimeType)
            // Keep file copying bounded even when the input cannot be memory mapped.
            withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 65536) { buffer in
                guard let baseAddress = buffer.baseAddress else {
                    return
                }
                // Snapshot the length before writing headers: the source can alias this output.
                var remainingBytes = Int(fileSize)
                while remainingBytes > 0, !closed, firstError == nil {
                    let count = input.read(baseAddress, maxLength: min(buffer.count, remainingBytes))
                    guard count > 0 else {
                        firstError = input.currentError ?? CocoaError(.fileReadUnknown)
                        return
                    }
                    write(UnsafeBufferPointer(start: baseAddress, count: count))
                    remainingBytes -= count
                }
            }
            return self
        }

        /// Add a binary payload
        /// - parameter name: The name of the body part
        /// - parameter fileName: The filename
        /// - parameter mimeType: The mime type
        /// - parameter data: The encodable
        /// - returns: self
        @discardableResult public func addBinaryPart(_ name: String, fileName: String, mimeType: String = URLRequestBuilder.MimeType.binary.rawValue, data: Data) -> MultipartBody.Builder {
            guard !name.isEmpty, !fileName.isEmpty else {
                return self
            }
            writeBodyPart(name: name, fileName: fileName, mimeType: mimeType, data: data)
            return self
        }

        /// Add a binary payload
        /// - parameter name: The name of the body part
        /// - parameter mimeType: The mime type
        /// - parameter data: The encodable
        /// - returns: self
        @discardableResult public func addBinaryPart(_ name: String, mimeType: String = URLRequestBuilder.MimeType.binary.rawValue, data: Data) -> MultipartBody.Builder {
            guard !name.isEmpty else {
                return self
            }
            writeBodyPart(name: name, fileName: nil, mimeType: mimeType, data: data)
            return self
        }

        #if canImport(UIKit)
            /// Add a binary payload
            /// - parameter name: The name of the body part
            /// - parameter fileName: The filename
            /// - parameter image: The image to upload
            /// - parameter compression: The compression. 0.0 being max, 1.0 being none
            /// - returns: self
            @discardableResult public func addJpgPart(_ name: String, fileName: String, image: UIImage, compression: CGFloat = 1.0) -> MultipartBody.Builder {
                guard !closed, firstError == nil, !name.isEmpty, !fileName.isEmpty else {
                    return self
                }
                guard let data = image.jpegData(compressionQuality: compression) else {
                    fail(ApiError.requestEncodingFailed)
                    return self
                }
                writeBodyPart(name: name, fileName: fileName, mimeType: URLRequestBuilder.MimeType.jpeg.rawValue, data: data)
                return self
            }

            /// Add a binary payload
            /// - parameter name: The name of the body part
            /// - parameter fileName: The filename
            /// - parameter image: The image to upload
            /// - returns: self
            @discardableResult public func addPngPart(_ name: String, fileName: String, image: UIImage) -> MultipartBody.Builder {
                guard !closed, firstError == nil, !name.isEmpty, !fileName.isEmpty else {
                    return self
                }
                guard let data = image.pngData() else {
                    fail(ApiError.requestEncodingFailed)
                    return self
                }
                writeBodyPart(name: name, fileName: fileName, mimeType: URLRequestBuilder.MimeType.png.rawValue, data: data)
                return self
            }
        #endif

        /// Add a JSON payload
        ///
        /// ``build()`` throws the encoder's error when the value cannot be encoded.
        /// - parameter name: The name of the body part
        /// - parameter data: The encodable
        /// - parameter encoder: The JSON Encoder
        /// - returns: self
        @discardableResult public func addJsonPart(
            _ name: String,
            data: some Encodable,
            encoder: JSONEncoder = RoundTripSupport.makeJSONEncoder()
        ) -> MultipartBody.Builder {
            guard !closed, firstError == nil, !name.isEmpty else {
                return self
            }
            let encodedData: Data
            do {
                encodedData = try encoder.encode(data)
            } catch {
                fail(error)
                return self
            }
            writeBodyPart(name: name, fileName: nil, mimeType: URLRequestBuilder.MimeType.json.rawValue, data: encodedData)
            return self
        }

        /// Add a form-encoded payload
        /// - parameter name: The name of the body part
        /// - parameter data: The form parameters
        /// - returns: self
        @discardableResult public func addFormEncodedPart(_ name: String, data: [URLRequestBuilder.FormParameter]) -> MultipartBody.Builder {
            guard !closed, firstError == nil, let data = data.toBody() else {
                return self
            }
            writeBodyPart(name: name, fileName: nil, mimeType: URLRequestBuilder.MimeType.formEncoded.rawValue, data: data)
            return self
        }

        /// Escape a string for use in Content-Disposition header values
        /// - parameter value: The string to escape
        /// - returns: The escaped string safe for HTTP headers
        private func escapeHeaderValue(_ value: String) -> String {
            value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
        }

        /// Write a body part
        /// - parameter name: The name of the body part
        /// - parameter fileName: The filename of the file
        /// - parameter mimeType: The mimeType of the data
        /// - parameter data: The data to append
        private func writeBodyPart(name: String, fileName: String?, mimeType: String, data: Data) {
            guard !closed, firstError == nil else {
                return
            }
            writeBodyPartHeader(name: name, fileName: fileName, mimeType: mimeType)
            write(data)
        }

        private func writeBodyPartHeader(name: String, fileName: String?, mimeType: String) {
            let escapedName = escapeHeaderValue(name)
            write("\(Self.crlf)--\(boundary)\(Self.crlf)")
            if let fileName {
                let escapedFileName = escapeHeaderValue(fileName)
                write("Content-Disposition: form-data; name=\"\(escapedName)\"; filename=\"\(escapedFileName)\"\(Self.crlf)")
            } else {
                write("Content-Disposition: form-data; name=\"\(escapedName)\"\(Self.crlf)")
            }
            write("Content-Type: \(mimeType)\(Self.crlf)\(Self.crlf)")
        }

        /// Write a Data
        /// - parameter value: The data to write
        private func write(_ value: Data) {
            value.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                write(bytes.bindMemory(to: UInt8.self))
            }
        }

        private func write(_ bytes: UnsafeBufferPointer<UInt8>) {
            guard !closed, firstError == nil, let baseAddress = bytes.baseAddress else {
                return
            }
            var offset = 0
            while offset < bytes.count {
                let written = data.write(baseAddress.advanced(by: offset), maxLength: min(65536, bytes.count - offset))
                guard written > 0 else {
                    firstError = data.currentError ?? CocoaError(.fileWriteUnknown)
                    return
                }
                offset += written
            }
        }

        /// Write a string
        /// - parameter value: The string to write
        private func write(_ value: String) {
            write(Data(value.utf8))
        }

        /// Finish the body
        /// - returns: The body's data, mapped to virtual memory
        /// - throws: The error of the first part that could not be added, or the write error. The
        ///   incomplete file is removed.
        public func build() throws -> MultipartBody {
            guard !closed else {
                throw CocoaError(.fileWriteUnknown)
            }
            write("\(Self.crlf)--\(boundary)--\(Self.crlf)")
            data.close()
            closed = true
            do {
                if let error = firstError ?? data.currentError {
                    throw error
                }
                let fileSize = try Self.sizeOfRegularFile(at: url)
                return MultipartBody(contentType: "multipart/form-data; boundary=\(boundary)", url: url, size: fileSize)
            } catch {
                if FileManager.default.fileExists(atPath: url.path) {
                    do {
                        try FileManager.default.removeItem(at: url)
                    } catch {
                        RoundTripSupport.log(error)
                    }
                }
                throw error
            }
        }
    }
}

private extension Stream {
    /// The error that stopped the stream, if any.
    var currentError: any Error? {
        #if canImport(FoundationNetworking)
            // swift-corelibs-foundation traps when `streamError` is read from a stream without an error.
            guard streamStatus == .error else {
                return nil
            }
        #endif
        return streamError
    }
}
