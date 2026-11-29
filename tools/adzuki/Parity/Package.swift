// swift-tools-version:5.9
// LedgerKit and adzuki side by side on LedgerKit's fixtures (adzuki from ../, after `uv run tools/adzuki/fetch.py`).
import PackageDescription

let package = Package(
    name: "AdzukiParity",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: ".."), .package(path: "../../../LedgerKit")],
    targets: [
        .testTarget(name: "ParityTests", dependencies: [.product(name: "Adzuki", package: "adzuki"),
                                                        .product(name: "LedgerKit", package: "LedgerKit")]),
    ]
)
