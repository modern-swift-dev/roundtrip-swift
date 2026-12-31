---
title: "Error cases"
description: "Every case of ApiError, and when RoundTrip uses it."
group: Reference
order: 2
---

# Error cases

`RestClient` throws `ApiError` for failures of a request. `HttpClient` throws `ApiError` for its own checks, and the original error when the transfer fails. `error.asApiError` turns any error into one of these cases:

| Case | When |
| --- | --- |
| `networkUnreachable` | The server can't be reached, the connection was lost, or the request timed out. Also after too many redirects. |
| `invalidStatusCode` | The server sent a status that you did not accept. The case holds the status and the response, except for a stream of `HttpClient`, which has only the status. |
| `emptyResponseBody` | There is no body to decode. |
| `responseDecodingFailed` | The body does not match your type, or the response is not valid. Also when `NetworkService.download` can't move the file to its destination. The case holds the body, if there is one, and the underlying error. |
| `cancelled` | The Swift task or the request was cancelled, or its client was invalidated. |
| `insecureConnection` | The TLS connection failed, the certificate is not trusted, or App Transport Security blocked the request. |
| `authenticationRequired` | `requireApiKey()` found no API key. |
| `invalidURL` | `RestClient` has no base URL, or a background transfer has no `http` or `https` URL. |
| `requestEncodingFailed` | The URL is not valid, or a multipart part has no content. |
| `fileNotFound` | The file to upload is missing or can't be read. The case holds its URL. |
| `fileSystemError` | `URLSession` could not write a file, or `BackgroundHttpClient` could not save a download. |
| `unknown` | Any other error, which the case holds. An example is a download of `HttpClient` to a destination that already has a file. |
| `fileSizeTooBig`, `unsupportedFileType` | RoundTrip does not use them. They are there for your own checks. |

The Combine publishers of `HttpClient` wrap a transfer error in `unknown`, and `asApiError` does not change it. Read the `URLError` inside.

## Report errors

`ApiError.isCapturable` says whether an error deserves a report to a service that collects crashes and errors. It is `false` for `networkUnreachable`, `insecureConnection`, `authenticationRequired`, and `cancelled`. For `unknown`, it depends on the error inside.

The description of an `ApiError` leaves out the headers and body of its response, so that a log does not record a secret.

## See also

- [Errors and decoding](/docs/roundtrip-swift/api/roundtrip/documentation/roundtrip/errorsanddecoding/) for `HttpClient`.
- [REST errors and decoding](/docs/roundtrip-swift/api/roundtrip-rest/documentation/roundtriprest/errorsanddecoding/) for `RestClient`, and how to observe all its errors.
