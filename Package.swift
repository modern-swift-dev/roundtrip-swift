// swift-tools-version: 6.4

import PackageDescription

let strictConcurrencySettings: [SwiftSetting] = [
    .enableExperimentalFeature("StrictConcurrency")
]

let applePlatforms: [Platform] = [
    .iOS,
    .macOS,
    .tvOS,
    .watchOS,
    .visionOS
]

let kronosPlatforms: [Platform] = [
    .iOS,
    .macOS,
    .tvOS,
    .visionOS
]

/// On Linux, swift-nio runs WebSocket connections: FoundationNetworking hands WebSockets to libcurl,
/// which most distributions build without WebSocket support.
let webSocketPlatforms: [Platform] = [
    .linux
]

let package = Package(
    name: "RoundTrip",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
        .tvOS(.v18),
        .watchOS(.v11),
        .visionOS(.v2)
    ],
    products: [
        .library(name: "RoundTrip", targets: ["RoundTrip"]),
        .library(name: "RoundTripREST", targets: ["RoundTripREST"])
    ],
    // `from:` rather than `exact:`, so that apps that also depend on these packages resolve one version.
    dependencies: [
        .package(
            url: "https://github.com/swiftlang/swift-docc-plugin",
            from: "1.5.0"
        ),
        .package(
            url: "https://github.com/MobileNativeFoundation/Kronos.git",
            from: "4.3.1"
        ),
        .package(
            url: "https://github.com/WeTransfer/Mocker.git",
            from: "3.0.2"
        ),
        .package(
            url: "https://github.com/apple/swift-nio.git",
            from: "2.87.0"
        ),
        .package(
            url: "https://github.com/apple/swift-nio-ssl.git",
            from: "2.35.0"
        )
    ],
    targets: [
        .target(
            name: "RoundTrip",
            dependencies: [
                .product(
                    name: "Kronos",
                    package: "Kronos",
                    condition: .when(platforms: kronosPlatforms)
                ),
                .product(name: "NIOCore", package: "swift-nio", condition: .when(platforms: webSocketPlatforms)),
                .product(name: "NIOPosix", package: "swift-nio", condition: .when(platforms: webSocketPlatforms)),
                .product(name: "NIOHTTP1", package: "swift-nio", condition: .when(platforms: webSocketPlatforms)),
                .product(name: "NIOWebSocket", package: "swift-nio", condition: .when(platforms: webSocketPlatforms)),
                .product(name: "NIOSSL", package: "swift-nio-ssl", condition: .when(platforms: webSocketPlatforms))
            ],
            swiftSettings: strictConcurrencySettings
        ),
        .target(
            name: "RoundTripREST",
            dependencies: ["RoundTrip"],
            swiftSettings: strictConcurrencySettings
        ),
        // A loopback HTTP, HTTPS and WebSocket server for the tests. No product exposes it.
        .target(
            name: "LoopbackTestSupport",
            dependencies: [
                .product(name: "NIOCore", package: "swift-nio", condition: .when(platforms: [.linux])),
                .product(name: "NIOPosix", package: "swift-nio", condition: .when(platforms: [.linux])),
                .product(name: "NIOSSL", package: "swift-nio-ssl", condition: .when(platforms: [.linux]))
            ],
            path: "Tests/LoopbackTestSupport",
            swiftSettings: strictConcurrencySettings
        ),
        .testTarget(
            name: "RoundTripTests",
            dependencies: [
                "RoundTrip",
                "LoopbackTestSupport",
                .product(
                    name: "Mocker",
                    package: "Mocker",
                    condition: .when(platforms: applePlatforms)
                )
            ],
            swiftSettings: strictConcurrencySettings
        ),
        .testTarget(
            name: "RoundTripRESTTests",
            dependencies: [
                "RoundTripREST",
                "LoopbackTestSupport",
                .product(
                    name: "Mocker",
                    package: "Mocker",
                    condition: .when(platforms: applePlatforms)
                )
            ],
            swiftSettings: strictConcurrencySettings
        )
    ],
    swiftLanguageModes: [.v6]
)
