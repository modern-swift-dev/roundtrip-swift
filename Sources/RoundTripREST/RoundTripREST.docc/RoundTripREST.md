# ``RoundTripREST``

Build API clients on top of RoundTrip's request and transfer types.

## Overview

``RestClient`` combines a base URL provider, optional API key and default header providers, a network service, JSON coders, and an error publisher. It validates expected status codes before returning raw or decoded responses.

RoundTripREST supports iOS 18, macOS 15, tvOS 18, watchOS 11, visionOS 2, and Linux. On Linux, the Combine API and `WSSClient` are unavailable, and `RestClient` has no `errorSubject`. Keep clients and services for the life of the process there, because Foundation can abort the process when one is released after an HTTPS call. The README lists the differences.

## Topics

### Essentials

- <doc:RESTClientGuide>
- <doc:RESTServerSentEvents>
- <doc:RESTWebSockets>
- <doc:ErrorsAndDecoding>
- <doc:CancellationAndConcurrency>

### Development

- <doc:Testing>
- <doc:MigrationFromSwiftLibs>
