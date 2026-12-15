// swift-tools-version:6.0
import PackageDescription

// Swift 6 language mode (the default for tools version 6.0): data-race safety is checked
// at compile time.
var targets: [Target] = [
    // Pure decision logic. No Apple-only frameworks, so it builds and tests anywhere.
    .target(name: "ProximityCore"),
    .testTarget(name: "ProximityCoreTests", dependencies: ["ProximityCore"])
]

var products: [Product] = [
    .library(name: "ProximityCore", targets: ["ProximityCore"])
]

#if os(macOS)
targets.append(.executableTarget(name: "MacBookLock", dependencies: ["ProximityCore"]))
products.append(.executable(name: "MacBookLock", targets: ["MacBookLock"]))
#endif

let package = Package(
    name: "MacBookLock",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets
)
