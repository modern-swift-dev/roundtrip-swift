#if canImport(Combine)
    import Combine
    import Foundation
    import RoundTrip
    import Testing

    @Suite(.serialized) struct ApiErrorTests {

        @Test(arguments: [
            URLError.Code.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .timedOut,
            .networkConnectionLost, .dataNotAllowed, .dnsLookupFailed, .cannotLoadFromNetwork,
            .callIsActive, .internationalRoamingOff, .httpTooManyRedirects, .resourceUnavailable,
            .redirectToNonExistentLocation
        ])
        func `url error maps to network unreachable`(code: URLError.Code) {
            guard case .networkUnreachable = URLError(code).asApiError else {
                Issue.record("Expected networkUnreachable")
                return
            }
        }

        @Test(arguments: [
            URLError.Code.cannotCloseFile, .cannotCreateFile, .cannotMoveFile, .cannotOpenFile,
            .cannotWriteToFile, .noPermissionsToReadFile
        ])
        func `url error maps to file system error`(code: URLError.Code) {
            guard case .fileSystemError = URLError(code).asApiError else {
                Issue.record("Expected fileSystemError")
                return
            }
        }

        @Test(arguments: [URLError.Code.unsupportedURL, .badURL, .fileDoesNotExist, .fileIsDirectory])
        func `url error maps to request encoding failed`(code: URLError.Code) {
            guard case .requestEncodingFailed = URLError(code).asApiError else {
                Issue.record("Expected requestEncodingFailed")
                return
            }
        }

        @Test(arguments: [
            URLError.Code.badServerResponse, .dataLengthExceedsMaximum, .cannotDecodeContentData,
            .cannotDecodeRawData, .cannotParseResponse, .downloadDecodingFailedMidStream,
            .downloadDecodingFailedToComplete, .zeroByteResource
        ])
        func `url error maps to response decoding failed`(code: URLError.Code) {
            guard case .responseDecodingFailed = URLError(code).asApiError else {
                Issue.record("Expected responseDecodingFailed")
                return
            }
        }

        @Test(arguments: [
            URLError.Code.userAuthenticationRequired, .userCancelledAuthentication, .secureConnectionFailed,
            .serverCertificateHasBadDate, .serverCertificateUntrusted,
            .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
            .appTransportSecurityRequiresSecureConnection
        ])
        func `url error maps to insecure connection`(code: URLError.Code) {
            guard case .insecureConnection = URLError(code).asApiError else {
                Issue.record("Expected insecureConnection")
                return
            }
        }

        @Test func `url error cancelled`() {
            guard case .cancelled = URLError(.cancelled).asApiError else {
                Issue.record("Expected cancelled")
                return
            }
        }

        @Test func `url error unknown code`() {
            guard case .unknown = URLError(.backgroundSessionWasDisconnected).asApiError else {
                Issue.record("Expected unknown")
                return
            }
        }

        // MARK: - Non-URLError Mapping

        @Test func `non URL error maps to unknown`() {
            struct CustomError: Error {}
            let error = CustomError()
            let apiError = error.asApiError
            if case .unknown = apiError {
                // success
            } else {
                Issue.record("Expected unknown, got \(apiError)")
            }
        }

        @Test func `cancellation error maps to cancelled`() {
            guard case .cancelled = CancellationError().asApiError else {
                Issue.record("Expected cancelled")
                return
            }
        }

        @Test func `api error returns self`() {
            let apiError = ApiError.networkUnreachable
            let result = apiError.asApiError
            if case .networkUnreachable = result {
                // success
            } else {
                Issue.record("Expected networkUnreachable, got \(result)")
            }
        }

        // MARK: - Combine Fail Tests

        @Test func `fail publisher`() {
            let apiError = ApiError.networkUnreachable
            let publisher: AnyPublisher<String, ApiError> = apiError.fail()

            var receivedError: ApiError?
            let cancellable = publisher.sink(
                receiveCompletion: { completion in
                    if case let .failure(error) = completion {
                        receivedError = error
                    }
                },
                receiveValue: { _ in }
            )

            _ = cancellable
            if case .networkUnreachable = receivedError {
                // success
            } else {
                Issue.record("Expected networkUnreachable error")
            }
        }

        @Test func `is capturable unknown with regular error`() {
            struct RegularError: Error {}
            let apiError = ApiError.unknown(RegularError())
            #expect(apiError.isCapturable == false)
        }

        @Test func `is capturable network unreachable`() {
            let apiError = ApiError.networkUnreachable
            #expect(apiError.isCapturable == false)
        }

        @Test func `is capturable invalid URL`() {
            let apiError = ApiError.invalidURL
            #expect(apiError.isCapturable == true)
        }

        @Test func `is capturable invalid status code`() {
            let apiError = ApiError.invalidStatusCode(404)
            #expect(apiError.isCapturable == true)
        }

        @Test func `is capturable request encoding failed`() {
            let apiError = ApiError.requestEncodingFailed
            #expect(apiError.isCapturable == true)
        }

        @Test func `is capturable response decoding failed`() {
            struct TestError: Error {}
            let apiError = ApiError.responseDecodingFailed(nil, TestError())
            #expect(apiError.isCapturable == true)
        }

        @Test func `is capturable empty response body`() {
            let apiError = ApiError.emptyResponseBody
            #expect(apiError.isCapturable == true)
        }

        @Test func `is capturable insecure connection`() {
            let apiError = ApiError.insecureConnection
            #expect(apiError.isCapturable == false)
        }

        @Test func `is capturable file system error`() {
            let apiError = ApiError.fileSystemError
            #expect(apiError.isCapturable == true)
        }

        @Test func `is capturable cancelled`() {
            let apiError = ApiError.cancelled
            #expect(apiError.isCapturable == false)
        }

        @Test func `is capturable file size too big`() {
            let apiError = ApiError.fileSizeTooBig(1024)
            #expect(apiError.isCapturable == true)
        }

        @Test func `is capturable unsupported file type`() {
            let apiError = ApiError.unsupportedFileType
            #expect(apiError.isCapturable == true)
        }
    }

#endif
