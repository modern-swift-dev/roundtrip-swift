import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public extension URLRequest {

    /// Sets a header, replacing the value it has. A `nil` value removes the header.
    mutating func add(header value: String?, named name: String) {
        setValue(value, forHTTPHeaderField: name)
    }
}
