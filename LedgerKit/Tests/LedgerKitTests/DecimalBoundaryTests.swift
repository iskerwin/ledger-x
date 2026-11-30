import Foundation
import XCTest
import Adzuki
@testable import LedgerKit

/// adzuki gives numbers as decimal strings; LedgerKit keeps the nearest `Double` and the number of decimals it was
/// written with (`digits`), writes a number back into a ledger with `numText` and shows it with `toFixed` at those
/// digits. This checks both trips on every number adzuki reads, books or works out for the fixture ledgers: units,
/// costs, prices, balances and their tolerances, price directives and metadata. A number of more than 15 significant
/// digits is one adzuki worked out (a per-unit cost or price from a total, to 28 digits): LedgerKit writes back the
/// posting's own text for those, so it only has to be the nearest `Double`.
final class DecimalBoundaryTests: XCTestCase {
    static let ledgers = ["docs", "errors", "full", "money", "plugins", "realistic"]

    func testEveryNumberSurvivesTheTripThroughDouble() throws {
        var checked = 0, workedOut = 0
        for name in Self.ledgers {
            let dir = fixtureURL(name)
            let files = folderFiles(dir)
            let (l, _) = adzukiRead(root: "main.bean", paths: Set(files)) {
                try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8)
            }
            for n in Self.numbers(l) {
                let exact = try XCTUnwrap(Decimal(string: n), "\(name): \(n)")
                let d = try XCTUnwrap(Double(n), "\(name): \(n)")
                if Self.significant(n) > 15 {
                    XCTAssertEqual(d, (exact as NSDecimalNumber).doubleValue, accuracy: abs(d) * 1e-15, "\(name): \(n)")
                    workedOut += 1
                    continue
                }
                let written = numText(d), shown = toFixed(d, Self.places(n))
                XCTAssertEqual(Decimal(string: written), exact, "\(name): \(n) is written back as \(written)")
                XCTAssertEqual(Decimal(string: shown), exact, "\(name): \(n) is shown as \(shown)")
                checked += 1
            }
        }
        // the fixtures hold thousands of numbers; an empty walk would pass vacuously
        XCTAssertGreaterThan(checked, 1000)
        XCTAssertLessThan(workedOut, checked / 100)
    }

    /// the boundary's limits: up to 15 significant digits and 10 decimals, from 0.000001 up, come back exactly, as
    /// written (below 0.000001 `numText` takes JS's exponent form for 2 decimals and writes 0.00)
    func testTheLimitsComeBack() {
        for n in ["999999999999.999", "-0.000001", "0.0000012345", "123456789.012345", "-0.687279", "1234567.89", "0.6872790"] {
            XCTAssertEqual(toFixed(Double(n)!, Self.places(n)), n)
            XCTAssertEqual(Decimal(string: numText(Double(n)!)), Decimal(string: n))
        }
    }

    static func significant(_ n: String) -> Int {
        let digits = n.filter(\.isNumber).drop { $0 == "0" }
        return n.contains(".") ? digits.count : digits.reversed().drop { $0 == "0" }.count
    }

    static func places(_ n: String) -> Int {
        guard let dot = n.firstIndex(of: ".") else { return 0 }
        return n[n.index(after: dot)...].prefix { $0.isNumber }.count
    }

    static func numbers(_ l: Adzuki.Ledger) -> [String] {
        var out: [String] = []
        func amount(_ a: Adzuki.Amount?) { if let n = a?.number { out.append(n) } }
        func meta(_ m: [MetaEntry]?) {
            for x in m ?? [] {
                switch x.value {
                case .number(let n): out.append(n)
                case .amount(let a): amount(a)
                default: break
                }
            }
        }
        for d in l.directives {
            meta(d.meta)
            switch d.kind {
            case let .balance(_, a, tolerance, _):
                amount(a)
                if let t = tolerance { out.append(t) }
            case let .price(_, a): amount(a)
            case let .transaction(_, _, _, _, _, postings):
                for p in postings {
                    amount(p.units)
                    amount(p.price)
                    meta(p.meta)
                    switch p.cost {
                    case let .cost(n, _, _, _)?: out.append(n)
                    case let .spec(per, total, _, _, _, _, _)?:
                        if let n = per { out.append(n) }
                        if let n = total { out.append(n) }
                    case nil: break
                    }
                }
            default: break
            }
        }
        return out
    }
}
