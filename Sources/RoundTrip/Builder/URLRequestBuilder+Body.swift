import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

// MARK: - Body
public extension URLRequestBuilder {

    /// Set a Binary Body
    /// - parameter body: the data of the body
    /// - returns: `self`
    func setBody(_ body: Data) -> Self {
        self.body = body
        _ = addHeader(.contentLength(UInt64(body.count)))
        return self
    }

    /// Unwrap the data before passing it to `setBody`.
    ///
    /// Without this member, `setBody` with a `Data?` would pick the `Encodable` overload and send the bytes as
    /// Base64 text in JSON. It is a property because the compiler would rank an unavailable method below
    /// that overload, but checks the availability of a getter only after it has picked one.
    var setBody: (Data?) -> URLRequestBuilder {
        @available(*, unavailable, message: "Unwrap the Data before passing it to setBody. A Data? would be sent as Base64 text in JSON.")
        get { fatalError("Unavailable") }
    }

    /// Set a JSON Body
    /// - parameter body: The `Encodable` body
    /// - parameter encoder: The JSONEncoder
    /// - returns: `self`
    /// - throws: An error if the encoder cannot encode the body.
    @_disfavoredOverload
    func setBody(
        _ body: any Encodable,
        encoder: JSONEncoder = RoundTripSupport.makeJSONEncoder()
    ) throws -> Self {
        let data = try encoder.encode(body)
        self.body = data
        _ = addHeader(.contentType(.json))
        _ = addHeader(.contentLength(UInt64(data.count)))
        return self
    }

    /// Set a multi part body
    /// - parameter body: The `Multipart` body
    /// - parameter includeBinaryBody: Whether to load the multipart file into the request body
    /// - returns: `self`
    /// - throws: An error if the multipart file cannot be read.
    func setBody(_ body: MultipartBody, includeBinaryBody: Bool = false) throws -> Self {
        body.apply(self)

        if includeBinaryBody {
            let data = try Data(contentsOf: body.url, options: .mappedIfSafe)
            self.body = data
        } else {
            self.body = nil
        }
        return self
    }
}
