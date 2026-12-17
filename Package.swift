// swift-tools-version:6.0
import PackageDescription

// Swift 6 language mode (the default for tools version 6.0): data-race safety is checked
// at compile time.
var targets: [Target] = [
    // Pure decision logic. No Apple-only frameworks, so it builds and tests anywhere.
    .target(name: "ProximityCore"),
    // Peer Lock protocol (frames, pairing codes, replay guard, policies). Uses CryptoKit on
    // Apple platforms and swift-crypto (same API) elsewhere, so the shipped app does not
    // contain swift-crypto: it is only built for the Linux tests.
    .target(
        name: "PeerLink",
        dependencies: [
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux]))
        ]
    ),
    .testTarget(name: "ProximityCoreTests", dependencies: ["ProximityCore"]),
    .testTarget(name: "PeerLinkTests", dependencies: ["PeerLink"])
]

var products: [Product] = [
    .library(name: "ProximityCore", targets: ["ProximityCore"]),
    .library(name: "PeerLink", targets: ["PeerLink"])
]

#if os(macOS)
targets.append(.executableTarget(name: "MacBookLock", dependencies: ["ProximityCore", "PeerLink"]))
products.append(.executable(name: "MacBookLock", targets: ["MacBookLock"]))
#endif

let package = Package(
    name: "MacBookLock",
    platforms: [.macOS(.v14)],
    products: products,
    dependencies: [
        // Exact pin; Package.resolved is committed and Dependabot proposes updates after a cooldown.
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "5.2.0")
    ],
    targets: targets
)
