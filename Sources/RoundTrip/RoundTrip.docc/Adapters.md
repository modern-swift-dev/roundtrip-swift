# Request adapters

Change a request, such as adding a header, before a publisher sends it.

Conform to ``URLRequestAdapter`` to derive a request with headers or other changes. `URLSession.DataTaskPublisher.adapt(_:)` applies the adapter before returning a replacement publisher. The upload and download publishers that RoundTrip adds to `URLSession` have the same method.

```swift
import Combine
import Foundation
import RoundTrip

struct BearerToken: URLRequestAdapter {
    let token: String

    func adapt(_ request: URLRequest) -> URLRequest {
        var request = request
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }
}

let publisher = URLSession.shared
    .dataTaskPublisher(for: URL(string: "https://example.com/me")!)
    .adapt(BearerToken(token: "secret"))
```

Adapters are a Combine utility. For async requests, apply the same request mutation before passing the request to `HttpClient`.
