import XCTest
@testable import LedgerKit

/// LedgerKit built with adzuki (tools/adzuki/release.json pins the release)
final class AdzukiLoadTests: XCTestCase {
    func testLinked() {
        XCTAssertEqual(adzukiVersion(), "0.2.0")
    }
}
