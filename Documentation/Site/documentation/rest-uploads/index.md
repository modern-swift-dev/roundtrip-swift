---
title: "Upload files with a REST client"
description: "Send one file or a multipart form with RestClient, and show the progress."
group: Guides
order: 4
---

# Upload files with a REST client

`RestClient` uploads from a file, so a large body does not have to fit in memory. The samples take a client that is [already set up](/docs/roundtrip-swift/api/roundtrip-rest/documentation/roundtriprest/restclientguide/). For `HttpClient`, see [Multipart uploads](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/multipart/).

## Upload one file

The body of the request is the file. Set its type on the request.

```swift
import Foundation
import RoundTrip
import RoundTripREST

struct ReplacePhoto: URLRequestConvertible {
    let mimeType: String

    func buildRequest(baseUrl: URL?, encoder _: JSONEncoder) throws -> URLRequest {
        guard let baseUrl else { throw ApiError.invalidURL }
        var request = URLRequest(url: baseUrl.appending(path: "photo"))
        request.put()
        request.contentType(mimeType: mimeType)
        return request
    }
}

func replacePhoto(with file: URL, using client: RestClient) async throws {
    let _: ApiResponse = try await client.upload(
        request: ReplacePhoto(mimeType: file.preferedMimeType),
        fileUrl: file,
        validStatusCode: [200, 204]
    )
}
```

Uploads accept status `200` and `201` by default.

## Upload a multipart form

A form sends files and fields in one request. Give the request a second conformance, `MultipartBodyConvertible`, that builds the body.

```swift
struct SendReceipt: URLRequestConvertible, MultipartBodyConvertible {
    let title: String
    let file: URL

    func buildRequest(baseUrl: URL?, encoder _: JSONEncoder) throws -> URLRequest {
        guard let baseUrl else { throw ApiError.invalidURL }
        return URLRequest(url: baseUrl.appending(path: "receipts"))
    }

    func multiPartBody(encoder: JSONEncoder) throws -> MultipartBody {
        guard let builder = try MultipartBody.Builder() else {
            throw ApiError.fileSystemError
        }
        return try builder
            .addJsonPart("metadata", data: ["title": title], encoder: encoder)
            .addBinaryPart("file", fileName: file.lastPathComponent, mimeType: file.preferedMimeType, file: file)
            .build()
    }
}

struct Receipt: Decodable {
    let id: Int
}

func sendReceipt(_ file: URL, using client: RestClient, progress: Progress? = nil) async throws -> Receipt {
    let result: ApiOperationResult<Receipt> = try await client.postMultipart(
        request: SendReceipt(title: "Lunch", file: file),
        progress: progress
    )
    return result.value
}
```

The client sends the form as `POST` unless the request sets another method, sets its `Content-Type`, and deletes the temporary file of the body. `build()` throws when a part can't be added, for example because its file is missing.

## Show the progress

Pass a `Progress` with a total of 0. The upload adds its size to the total. [Upload progress](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/asyncrequests/#Upload-progress) explains how uploads share a progress, and what Linux reports.

```swift
@MainActor final class ReceiptUpload {
    let progress = Progress(totalUnitCount: 0)

    func start(_ file: URL, using client: RestClient) async throws -> Receipt {
        try await sendReceipt(file, using: client, progress: progress)
    }
}
```

## Limits

An upload fails after one hour without activity. [Uploads](/docs/roundtrip-swift/api/roundtrip-rest/documentation/roundtriprest/restclientguide/#Uploads) in the REST client article shows how to change the time, and which method and `Accept` header the client sends.
