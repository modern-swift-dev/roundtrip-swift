# ``RoundTripREST``

Build API clients on top of RoundTrip's request and transfer types.

## Overview

``RestClient`` combines a base URL provider, optional API key and default header providers, a network service, JSON coders, and an error publisher. It validates expected status codes before returning raw or decoded responses.

RoundTripREST supports iOS 18, macOS 15, tvOS 18, watchOS 11, visionOS 2, and Linux. On Linux, the Combine API and `WSSClient` are unavailable, and `RestClient` has no `errorSubject`. The README lists the differences.

The watchOS lane runs the remaining compatible suites. Five Mocker-backed test files use `#if !os(watchOS)` because watchOS does not route POST and upload requests through a custom `URLProtocol`. The other Apple platforms run those tests.

## Topics

### Essentials

- <doc:RESTClient>
- <doc:RESTServerSentEvents>
- <doc:RESTWebSockets>
- <doc:ErrorsAndDecoding>
- <doc:CancellationAndConcurrency>

### Development

- <doc:Testing>
- <doc:MigrationFromSwiftLibs>
