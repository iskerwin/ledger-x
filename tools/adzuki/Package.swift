// swift-tools-version:5.9
// adzuki for Ledger X: the pinned release (`uv run tools/adzuki/fetch.py` puts it in Vendor/), as the `Adzuki` library.
// Its Swift declares `Ledger`, `Posting`, `LedgerError` and others: import it in one file and qualify, never in a
// module that also imports LedgerKit unqualified.
import PackageDescription

let package = Package(
    name: "Adzuki",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "Adzuki", targets: ["Adzuki"])],
    targets: [
        .binaryTarget(name: "AdzukiFFI", path: "Vendor/AdzukiFFI.xcframework"),
        .target(name: "Adzuki", dependencies: ["AdzukiFFI"], path: "Vendor/Sources"),
    ]
)
