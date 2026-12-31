#!/usr/bin/env bash
# Compiles the Swift samples of the README, the site and the DocC catalogs, so that they can't fall behind
# the API. It runs none of them, so no sample contacts a server.
#
# The samples of a page form one program in Swift 6 mode, as if a reader pasted them into a main.swift in
# order. A sample can therefore use what the page showed before it. Two comments change that:
#
#   <!-- separate example -->        The next sample starts a new program.
#   <!-- not compiled: <reason> -->  The next sample is skipped.
#
# A sample with the title "Package.swift" is part of a manifest, and is skipped too.
#
# The imports of a program decide where it is compiled: Combine and UIKit only on a Mac, UIKit against the
# iOS SDK, and FoundationNetworking only on Linux. Every other program is compiled on both. On Linux the
# script adds the import of FoundationNetworking, as the "Differences on Linux" page tells the reader to do.
set -euo pipefail

cd "$(dirname "$0")/.."
programs="$(mktemp -d)"
trap 'rm -rf "$programs"' EXIT
system="$(uname)"

find README.md Documentation/Site Sources -name '*.md' | while read -r page; do
    awk -v page="$page" -v os="$system" -v prefix="$programs/$(tr '/' '-' <<< "${page%.md}")" '
        function start() { program = sprintf("%s-%d.swift", prefix, ++count); isEmpty = 1 }
        # A sample that the rules below would miss must not pass unnoticed.
        function fail(message) { printf "%s:%d: error: %s\n", page, NR, message > "/dev/stderr"; failed = 1; exit 1 }
        BEGIN { start(); fence = "^```swift( title=\"[^\"]+\")?$" }
        !inside && tolower($0) ~ /^[ \t]*```+[ \t]*swift/ && $0 !~ fence { fail("write this fence as ```swift, without indentation") }
        !inside && skip && NF && $0 !~ fence { fail("expected the sample that is not compiled") }
        /^<!-- separate example -->$/ { start(); next }
        /^<!-- not compiled: .+ -->$/ { skip = 1; next }
        !inside && $0 ~ fence {
            inside = 1
            if (/title="Package.swift"/) skip = 1
            if (skip) next
            if (isEmpty && os == "Linux") print "import FoundationNetworking" > program
            isEmpty = 0
            printf "#sourceLocation(file: \"%s\", line: %d)\n", page, NR + 1 > program
            next
        }
        /^```$/ && inside { inside = 0; skip = 0; next }
        inside && !skip { print > program }
        END { if (!failed && inside) fail("this sample has no end") }
    ' "$page"
done

# Keeps the programs that this system can compile.
if [ "$system" = Linux ]; then
    unavailable='^import (Combine|UIKit)$'
else
    unavailable='^import FoundationNetworking$'
fi
grep -lE "$unavailable" "$programs"/*.swift | while read -r program; do
    echo "Skipped $(basename "$program" .swift): it is for another system."
    rm "$program"
done || true

# Emitting SIL, unlike type checking, also diagnoses data races. Some articles still explain deprecated API.
export options="-swift-version 6 -module-name Example -emit-sil -o /dev/null -warnings-as-errors -Wwarning DeprecatedDeclaration"
build() { swift build --product RoundTripREST "$@" >&2 && swift build "$@" --show-bin-path; }

if [ "$system" = Darwin ]; then
    products="$(build)"
    sdk="$(xcrun --show-sdk-path)"
    architecture="$(uname -m)"
    export macos="-sdk $sdk -target $architecture-apple-macosx15.0 -I $products"
    if grep -qE '^import UIKit$' "$programs"/*.swift; then
        triple="$architecture-apple-ios18.0-simulator"
        sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
        products="$(build --scratch-path .build/documentation-samples-ios --triple "$triple" --sdk "$sdk")"
        export ios="-sdk $sdk -target $triple -I $products"
    fi
else
    products="$(build)"
    # RoundTrip imports SwiftNIO here, whose modules need the module maps of their C targets.
    linux="-I $products"
    for headers in .build/checkouts/*/Sources/*/include; do linux+=" -I $headers"; done
    export linux
fi

# shellcheck disable=SC2016
printf '%s\0' "$programs"/*.swift | xargs -0 -n 1 -P 6 bash -c '
    platform="${linux:-$macos}"
    if grep -qE "^import UIKit$" "$0"; then platform="$ios"; fi
    swiftc $options $platform "$0"
'
echo "Compiled $(find "$programs" -name '*.swift' | wc -l | tr -d ' ') programs."
