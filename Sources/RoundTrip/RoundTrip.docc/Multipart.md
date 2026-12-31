# Multipart uploads

Upload files and fields in one multipart request.

``MultipartBody/Builder`` writes the multipart body to a temporary file, so a large upload does not have to fit in memory. Build it, upload it with `multiPartUpload`, and let the client clean it up after the transfer.

```swift
import Foundation
import RoundTrip

func sendReceipt(_ file: URL, using client: HttpClient) async throws {
    guard let builder = try MultipartBody.Builder() else {
        throw ApiError.fileSystemError
    }
    builder
        .addJsonPart("metadata", data: ["title": "Receipt"])
        .addBinaryPart(
            "file",
            fileName: "receipt.pdf",
            mimeType: "application/pdf",
            file: file
        )
    let body = try builder.build()

    let request = URLRequestBuilder(string: "https://example.com/uploads")!
        .setMethod(.post)
    let response = try await client.multiPartUpload(request: request, body: body)
    try response.checkForStatusCodeValidity(validStatusCode: [201])
}
```

With a `RestClient`, see [Upload files with a REST client](https://modern-swift-dev.github.io/docs/roundtrip-swift/documentation/rest-uploads/).

A body can be uploaded once. A second upload of the same body throws `ApiError.fileNotFound`, so build a new body to try again. In a Combine chain, put `cleanup(body:)` after `retry`.

Do not call `cleanup()` before the upload finishes. Call it yourself only when you build a body but do not give it to a client.

A file part holds the whole file as it is when the part is added, so later changes are not sent. A symlink is followed to its target. A directory, a device or a pipe cannot be a part.

The builder handles partial stream writes and reports write failures from `build()`. `build()` also throws when a part could not be added, for example because its file is missing or its value cannot be encoded. A failed build removes the incomplete temporary file instead of returning a truncated body.
