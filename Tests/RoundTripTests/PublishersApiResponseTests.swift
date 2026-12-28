#if canImport(Mocker)
    import Combine
    import Foundation
    import Mocker
    import RoundTrip
    import Testing

    @Suite(.serialized) struct PublishersApiResponseTests {

        // MARK: - validateStatus Tests

        @Test func `validate status success`() async throws {
            let response = ApiResponse(status: 200, data: "test".data(using: .utf8))
            let publisher = Just(response)
                .setFailureType(to: ApiError.self)
                .eraseToAnyPublisher()
                .validateStatus(codes: [200, 201])

            let result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ApiResponse, Error>) in
                var cancellable: AnyCancellable?
                cancellable = publisher.sink(
                    receiveCompletion: { completion in
                        if case let .failure(error) = completion {
                            continuation.resume(throwing: error)
                        }
                        cancellable?.cancel()
                    },
                    receiveValue: { response in
                        continuation.resume(returning: response)
                    }
                )
            }

            #expect(result.statusCode == 200)
        }

        @Test func `validate status failure`() async throws {
            let response = ApiResponse(status: 404, data: Data("missing".utf8), headers: ["Retry-After": "5"])
            let publisher = Just(response)
                .setFailureType(to: ApiError.self)
                .eraseToAnyPublisher()
                .validateStatus(codes: [200, 201])

            do {
                _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ApiResponse, Error>) in
                    var cancellable: AnyCancellable?
                    cancellable = publisher.sink(
                        receiveCompletion: { completion in
                            if case let .failure(error) = completion {
                                continuation.resume(throwing: error)
                            }
                            cancellable?.cancel()
                        },
                        receiveValue: { response in
                            continuation.resume(returning: response)
                        }
                    )
                }
                Issue.record("Should have thrown")
            } catch let error as ApiError {
                if case let .invalidStatusCode(code, response) = error {
                    #expect(code == 404)
                    #expect(response?.data == Data("missing".utf8))
                    #expect(response?.headers["Retry-After"] as? String == "5")
                } else {
                    Issue.record("Wrong error type")
                }
            }
        }

        @Test(arguments: [(200, true), (201, false), (401, false)])
        func `validate status accepts only 200 by default`(status: UInt, isValid: Bool) async {
            let publisher = Just(ApiResponse(status: status)).setFailureType(to: ApiError.self).validateStatus()

            let result = await Result { for try await _ in publisher.values {} }

            switch result {
                case .success:
                    #expect(isValid)
                case let .failure(ApiError.invalidStatusCode(code, _)):
                    #expect(!isValid && code == Int(status))
                case let .failure(error):
                    Issue.record("Unexpected error: \(error)")
            }
        }

        // MARK: - tryDecode Tests

        struct TestModel: Codable, Equatable {
            let id: Int
            let name: String
        }

        @Test func `try decode success`() async throws {
            let model = TestModel(id: 1, name: "test")
            let jsonData = try JSONEncoder().encode(model)
            let response = ApiResponse(status: 200, data: jsonData)

            let publisher = Just(response)
                .setFailureType(to: ApiError.self)
                .eraseToAnyPublisher()
                .tryDecode(TestModel.self, decoder: JSONDecoder())

            let result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<TestModel, Error>) in
                var cancellable: AnyCancellable?
                cancellable = publisher.sink(
                    receiveCompletion: { completion in
                        if case let .failure(error) = completion {
                            continuation.resume(throwing: error)
                        }
                        cancellable?.cancel()
                    },
                    receiveValue: { value in
                        continuation.resume(returning: value)
                    }
                )
            }

            #expect(result == model)
        }

        @Test(arguments: [nil, Data()])
        func `try decode fails with empty data`(data: Data?) async {
            let response = ApiResponse(status: 200, data: data)

            let publisher = Just(response)
                .setFailureType(to: ApiError.self)
                .eraseToAnyPublisher()
                .tryDecode(TestModel.self, decoder: JSONDecoder())

            do {
                _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<TestModel, Error>) in
                    var cancellable: AnyCancellable?
                    cancellable = publisher.sink(
                        receiveCompletion: { completion in
                            if case let .failure(error) = completion {
                                continuation.resume(throwing: error)
                            }
                            cancellable?.cancel()
                        },
                        receiveValue: { value in
                            continuation.resume(returning: value)
                        }
                    )
                }
                Issue.record("Should have thrown")
            } catch let error as ApiError {
                if case .emptyResponseBody = error {
                    // Expected
                } else {
                    Issue.record("Expected emptyResponseBody, got \(error)")
                }
            } catch {
                Issue.record("Unexpected error type: \(error)")
            }
        }

        @Test func `try decode fails with invalid JSON`() async {
            let invalidData = "not json".data(using: .utf8)
            let response = ApiResponse(status: 200, data: invalidData)

            let publisher = Just(response)
                .setFailureType(to: ApiError.self)
                .eraseToAnyPublisher()
                .tryDecode(TestModel.self, decoder: JSONDecoder())

            do {
                _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<TestModel, Error>) in
                    var cancellable: AnyCancellable?
                    cancellable = publisher.sink(
                        receiveCompletion: { completion in
                            if case let .failure(error) = completion {
                                continuation.resume(throwing: error)
                            }
                            cancellable?.cancel()
                        },
                        receiveValue: { value in
                            continuation.resume(returning: value)
                        }
                    )
                }
                Issue.record("Should have thrown")
            } catch let error as ApiError {
                if case let .responseDecodingFailed(data, _) = error {
                    #expect(data == invalidData)
                } else {
                    Issue.record("Expected responseDecodingFailed, got \(error)")
                }
            } catch {
                Issue.record("Unexpected error type: \(error)")
            }
        }

        // MARK: - cleanup Tests

        @Test func `cleanup calls cleanup on body`() async throws {
            guard let builder = try MultipartBody.Builder() else {
                Issue.record("Failed to create builder")
                return
            }

            builder.addPart(name: "field", part: .init(name: "field", text: "value"))

            let body = try builder.build()
            let fileURL = body.url

            #expect(FileManager.default.fileExists(atPath: fileURL.path))

            let response = ApiResponse(status: 200, data: nil)
            let publisher = Just(response)
                .setFailureType(to: ApiError.self)
                .eraseToAnyPublisher()
                .cleanup(body: body)

            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ApiResponse, Error>) in
                var cancellable: AnyCancellable?
                cancellable = publisher.sink(
                    receiveCompletion: { completion in
                        if case let .failure(error) = completion {
                            continuation.resume(throwing: error)
                        }
                        cancellable?.cancel()
                    },
                    receiveValue: { response in
                        continuation.resume(returning: response)
                    }
                )
            }

            #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        }
    }

#endif
