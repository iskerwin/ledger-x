// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LedgerKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "LedgerKit", targets: ["LedgerKit"])],
    // adzuki, Beancount's rules in Rust: the pinned release, fetched by `uv run tools/adzuki/fetch.py`
    dependencies: [.package(path: "../tools/adzuki")],
    targets: [
        // Sendable and actor checks where code opts into concurrency, as the apps' SWIFT_STRICT_CONCURRENCY: targeted
        .target(name: "LedgerKit", dependencies: [.product(name: "Adzuki", package: "adzuki")],
                swiftSettings: [.unsafeFlags(["-strict-concurrency=targeted"])]),
        .testTarget(name: "LedgerKitTests", dependencies: ["LedgerKit", .product(name: "Adzuki", package: "adzuki")], resources: [.copy("Fixtures")]),
    ]
)
