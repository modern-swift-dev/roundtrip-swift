import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public extension URLSession {

    /// Return an `URLSessionDataTask` for this `URLRequestConvertible`
    func dataTask(
        for convertible: any URLRequestConvertible,
        encoder: JSONEncoder = RoundTripSupport.makeJSONEncoder()
    ) throws -> URLSessionDataTask {
        let request = try convertible.buildRequest(baseUrl: nil, encoder: encoder)
        return dataTask(with: request)
    }

}
