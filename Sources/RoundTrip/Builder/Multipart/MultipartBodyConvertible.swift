import Foundation

/// A value that can provide the multipart body of a request, as `RestClient.postMultipart` and
/// `HttpClient.multiPartUpload` expect. Both delete the body's file after the upload.
public protocol MultipartBodyConvertible {
    /// Returns the body to upload.
    ///
    /// - parameter encoder: The encoder for JSON parts.
    /// - throws: An error when the body cannot be written.
    func multiPartBody(encoder: JSONEncoder) throws -> MultipartBody
}

extension MultipartBody: MultipartBodyConvertible {
    /// Returns the body itself. `encoder` is not used.
    public func multiPartBody(encoder _: JSONEncoder) throws -> MultipartBody {
        self
    }
}
