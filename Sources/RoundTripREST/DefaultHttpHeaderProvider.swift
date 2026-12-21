/// Protocol for providing default HTTP headers.
/// The REST client adds them to every request that does not set the same header itself.
public protocol DefaultHttpHeaderProvider: Sendable {
    /// Returns default headers to include in requests
    /// - Returns: Dictionary of header names and values
    func provideDefaultHeaders() -> [String: String]
}
