# Override with a shell-quoted file list to check only changed Swift files.
SWIFT_FILES ?= .

SHELL := /bin/bash

SCHEME ?= RoundTrip-Package
IOS_DESTINATION ?= platform=iOS Simulator,name=iPhone 18 Pro,OS=27.3
TVOS_DESTINATION ?= platform=tvOS Simulator,name=Apple TV 4K (4th generation),OS=27.3
WATCHOS_DESTINATION ?= platform=watchOS Simulator,name=Apple Watch Series 12 (46mm),OS=27.3
VISIONOS_DESTINATION ?= platform=visionOS Simulator,name=Apple Vision Pro,OS=27.3
.PHONY: setup format-check format lint test tests documentation examples check-documentation-samples \
	apple macos ios tvos watchos visionos

setup:
	brew bundle install
	mint bootstrap
	lefthook install

format-check:
	mint run --no-install nicklockwood/SwiftFormat $(SWIFT_FILES) --config .swiftformat --lint --quiet

format:
	mint run --no-install nicklockwood/SwiftFormat $(SWIFT_FILES) --config .swiftformat --quiet
	mint run --no-install realm/SwiftLint lint --config .swiftlint.yml --fix --quiet --force-exclude $(SWIFT_FILES)

lint: lint-workflows
	mint run --no-install realm/SwiftLint lint --config .swiftlint.yml --quiet --force-exclude $(SWIFT_FILES)

test: tests

tests:
	set -o pipefail && swift test | mint run --no-install cpisciotta/xcbeautify -q

documentation:
	bash Scripts/build-documentation.sh

examples:
	set -o pipefail && swift test --package-path Examples | mint run --no-install cpisciotta/xcbeautify -q

check-documentation-samples:
	bash Scripts/check-documentation-samples.sh

macos:
	set -o pipefail && xcodebuild test -scheme "$(SCHEME)" -destination 'platform=macOS' | mint run --no-install cpisciotta/xcbeautify -q

ios:
	set -o pipefail && xcodebuild test -scheme "$(SCHEME)" -destination "$(IOS_DESTINATION)" | mint run --no-install cpisciotta/xcbeautify -q

tvos:
	set -o pipefail && xcodebuild test -scheme "$(SCHEME)" -destination "$(TVOS_DESTINATION)" | mint run --no-install cpisciotta/xcbeautify -q

watchos:
	set -o pipefail && xcodebuild test -scheme "$(SCHEME)" -destination "$(WATCHOS_DESTINATION)" | mint run --no-install cpisciotta/xcbeautify -q

visionos:
	set -o pipefail && xcodebuild test -scheme "$(SCHEME)" -destination "$(VISIONOS_DESTINATION)" | mint run --no-install cpisciotta/xcbeautify -q

apple: macos ios tvos watchos visionos

.PHONY: lint-workflows

lint-workflows:
	actionlint
