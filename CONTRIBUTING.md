# Contributing

RoundTrip is in its first extraction from SwiftLibs. Keep changes focused on the HTTP or REST library, and update the matching DocC guide when a public API changes.

Run the repository checks described by the project tooling before opening a change. Do not edit generated documentation output by hand. The [central documentation repository](https://github.com/modern-swift-dev/docs) owns Astro, the shared theme, and website/API generation. It builds from `main` daily and on manual runs. Edit page Markdown in `Documentation/Site/` and keep DocC catalogs beside the module sources. See the [docs README](https://github.com/modern-swift-dev/docs/blob/main/README.md) for local build and preview commands. Do not commit generated HTML to this repository.

When reporting a bug, include the platform, the request or response shape when safe to share, and a small reproducer. For behavior changes, add tests that exercise the URL loading path without relying on a live service.

## Platform validation

RoundTrip supports watchOS 11. CI only builds and tests on Linux, so run `make apple` locally with Xcode 27.3 before merging, along with `make format-check` and `make lint`.

Some test files use `#if !os(watchOS)`. watchOS does not route POST and upload requests, and requests that ignore the local cache, through a custom `URLProtocol`, which the Mocker-backed and event stream tests need, and it restricts the listening sockets that the loopback tests need. The other Apple platforms run those tests.

On Linux, the HTTPS event stream and download tests create a certificate for `127.0.0.1` with `openssl` and add it to `/etc/ssl/certs` while they run, because Foundation trusts only the certificates of the system there. They need write access to that folder, which `root` has in the `swift:6.4` image. Without it they are skipped, except when `CI` is set.
