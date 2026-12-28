import Foundation
import RoundTrip

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Executes a request without applying access-token refresh behavior.
public typealias NetworkRequestExecutor = @Sendable (URLRequest) async throws -> ApiResponse

/// Refreshes an expired bearer access token.
///
/// ``NetworkService`` asks for a new token when the server answers `401` to a request with a
/// `Bearer` token, and sends the request again with the result. Requests that wait for the same token
/// share one refresh. The service remembers the last result, and uses it for a request that was sent
/// with the old token and is rejected after the refresh ended. When the remembered token is rejected
/// as well, the service asks for a replacement of that token.
///
/// A request with an `httpBodyStream` is not sent again, because its stream was already read. The
/// caller gets the `401` at once, without a refresh.
public protocol AccessTokenRefresher: AnyObject, Sendable {
    /// Returns a replacement token for the failed token, or `nil` when the
    /// request should not be retried.
    ///
    /// Send the refresh request with `execute`, which never refreshes. A refresher that calls the same
    /// service directly deadlocks when that request gets a `401` for the same token: the request
    /// waits for the refresh, which waits for the request.
    ///
    /// The service sets no time limit, and every request with the failed token waits for this
    /// method. Set a short `timeoutInterval` on the refresh request, and limit other waits yourself.
    func refreshAccessToken(
        after failedAccessToken: String,
        execute: @escaping NetworkRequestExecutor
    ) async throws -> String?
}
