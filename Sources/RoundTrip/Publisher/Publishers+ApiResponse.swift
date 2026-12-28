#if canImport(Combine)
    import Combine
    import Foundation
    import os

    public extension Publisher where Output == ApiResponse, Failure == ApiError {

        /// Fails with `ApiError.invalidStatusCode`, which holds the response, when the status is not one
        /// of the accepted codes
        ///
        /// - parameter codes: The accepted codes. Only `200` by default, so pass `201` or `204` when the
        ///   server answers with them
        /// - returns: The publisher
        func validateStatus(codes: [Int] = [200]) -> AnyPublisher<ApiResponse, ApiError> {
            flatMap { response -> AnyPublisher<ApiResponse, ApiError> in
                if !codes.contains(response.statusCode) {
                    return ApiError.invalidStatusCode(response.statusCode, response).fail()
                }

                return Just(response).setFailureType(to: ApiError.self).eraseToAnyPublisher()
            }.eraseToAnyPublisher()
        }

        /// Decodes the body as JSON. Fails with `ApiError.emptyResponseBody` when the body is nil or
        /// empty, and with `ApiError.responseDecodingFailed`, which holds the body, when it can't be decoded
        ///
        /// - returns: The publisher
        func tryDecode<T: Decodable>(
            _: T.Type,
            decoder: JSONDecoder = RoundTripSupport.makeJSONDecoder()
        ) -> AnyPublisher<T, ApiError> {
            tryMap {
                guard let data = $0.data, !data.isEmpty else {
                    throw ApiError.emptyResponseBody
                }
                do {
                    return try decoder.decode(T.self, from: data)
                } catch {
                    RoundTripSupport.log(error)
                    throw ApiError.responseDecodingFailed(data, error)
                }
            }
            .mapError(\.asApiError)
            .eraseToAnyPublisher()
        }

        /// Cleanup the multipart body after the request is complete
        ///
        /// Put this after `retry`. Otherwise the first failure deletes the file that the next attempt needs.
        func cleanup(body: MultipartBody) -> AnyPublisher<ApiResponse, ApiError> {
            handleEvents(
                receiveSubscription: nil,
                receiveOutput: nil,
                receiveCompletion: { _ in
                    body.cleanup()
                },
                receiveCancel: {
                    body.cleanup()
                }
            ).eraseToAnyPublisher()
        }

    }

#endif
