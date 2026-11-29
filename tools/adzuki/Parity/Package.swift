// swift-tools-version:5.9
// LedgerKit and adzuki side by side on LedgerKit's fixtures. Kept out of the apps: only this package needs the
// adzuki release (`uv run tools/adzuki/fetch.py` puts it in Vendor/).
import PackageDescription

let package = Package(
    name: "AdzukiParity",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../../LedgerKit")],
    targets: [
        .binaryTarget(name: "AdzukiFFI", path: "Vendor/AdzukiFFI.xcframework"),
        .target(name: "Adzuki", dependencies: ["AdzukiFFI"], path: "Vendor/Sources"),
        .testTarget(name: "ParityTests", dependencies: ["Adzuki", .product(name: "LedgerKit", package: "LedgerKit")]),
    ]
)
