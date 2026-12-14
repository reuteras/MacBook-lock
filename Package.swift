// swift-tools-version:5.9
import PackageDescription

var targets: [Target] = [
    // Pure decision logic. No Apple-only frameworks, so it builds and tests anywhere.
    .target(name: "ProximityCore"),
    .testTarget(name: "ProximityCoreTests", dependencies: ["ProximityCore"]),
]

var products: [Product] = [
    .library(name: "ProximityCore", targets: ["ProximityCore"]),
]

#if os(macOS)
targets.append(.executableTarget(name: "MacBookLock", dependencies: ["ProximityCore"]))
products.append(.executable(name: "MacBookLock", targets: ["MacBookLock"]))
#endif

let package = Package(
    name: "MacBookLock",
    platforms: [.macOS(.v13)],
    products: products,
    targets: targets
)
