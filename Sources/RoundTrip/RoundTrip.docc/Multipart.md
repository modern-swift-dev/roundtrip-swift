# Multipart uploads

Upload files and fields in one multipart request.

``MultipartBody/Builder`` writes the multipart body to a temporary file. Build it, upload it with `multiPartUpload`, and let the client clean it up after the transfer.

```swift
let builder = try MultipartBody.Builder()!
builder
    .addJsonPart("metadata", data: ["title": "Receipt"])
    .addBinaryPart(
        "file",
        fileName: "receipt.pdf",
        mimeType: "application/pdf",
        file: fileURL
    )

let body = try builder.build()
let request = URLRequestBuilder(string: "https://example.com/uploads")!
    .setMethod(.post)
let response = try await HttpClient().multiPartUpload(request: request, body: body)
try response.checkForStatusCodeValidity(validStatusCode: [201])
```

A body can be uploaded once. A second upload of the same body throws `ApiError.fileNotFound`, so build a new body to try again. In a Combine chain, put `cleanup(body:)` after `retry`.

Do not call `cleanup()` before the upload finishes. Call it yourself only when you build a body but do not give it to a client.

A file part holds the whole file as it is when the part is added, so later changes are not sent. A symlink is followed to its target. A directory, a device or a pipe cannot be a part.

The builder handles partial stream writes and reports write failures from `build()`. `build()` also throws when a part could not be added, for example because its file is missing or its value cannot be encoded. A failed build removes the incomplete temporary file instead of returning a truncated body.
