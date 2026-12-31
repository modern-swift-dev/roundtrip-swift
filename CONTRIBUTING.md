# Contributing

Keep changes focused on the HTTP or REST library, and update the matching guide or DocC article when a public API changes. Run the checks below before opening a change.

When reporting a bug, include the platform, the request or response shape when safe to share, and a small reproducer. For behavior changes, add tests that exercise the URL loading path without relying on a live service.

## Platform validation

RoundTrip supports watchOS 11. CI only builds and tests on Linux, so run `make apple` locally with Xcode 27.3 before merging, along with `make format-check` and `make lint`.

Some test files use `#if !os(watchOS)`. watchOS does not route POST and upload requests, and requests that ignore the local cache, through a custom `URLProtocol`, which the Mocker-backed and event stream tests need, and it restricts the listening sockets that the loopback tests need. The other Apple platforms run those tests.

On Linux, the HTTPS event stream and download tests create a certificate for `127.0.0.1` with `openssl` and add it to `/etc/ssl/certs` while they run, because Foundation trusts only the certificates of the system there. They need write access to that folder, which `root` has in the `swift:6.4` image. Without it they are skipped, except when `CI` is set.

## Examples

`Examples` is a package that uses this checkout. `make examples` runs its tests. `swift run --package-path Examples BasicUsage` builds a request and prepares it with a `RestClient`. It sends nothing unless you pass `--execute`.

## Documentation

The guides are Markdown files in [Documentation/Site](Documentation/Site), and the articles are in the DocC catalogs beside the sources. The [central documentation repository](https://github.com/modern-swift-dev/docs) builds them and the API reference into the website. Its README explains how guides are organized and how to preview them. A change appears on the website after the next release of this package. Do not commit generated HTML to this repository.

The README of this repository only introduces the package. Put everything else in a guide, or in a DocC article when it explains one type or feature.

Run `make check-documentation-samples` after changing a page. It compiles every Swift sample of the README, the guides, and the DocC articles, and runs none of them. The samples of a page form one program, so a sample can use what the page showed before it. Put `<!-- separate example -->` above a sample that starts over, and `<!-- not compiled: reason -->` above one that can't be compiled.

CI runs the check on Linux, where it skips the programs that import Combine or UIKit. Run it on a Mac after changing one of them. A Mac skips the programs that import FoundationNetworking.
