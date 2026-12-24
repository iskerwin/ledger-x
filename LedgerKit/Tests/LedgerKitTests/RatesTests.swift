import XCTest
@testable import LedgerKit

/// Rates as `buildRates` works them out, against the way it did before currencies were numbered (`reference`, kept
/// here as it was): every series the same, each date and value to the bit.
final class RatesTests: XCTestCase {
    func testTheSameAsBeforeOnEverySet() {
        for name in ["docs", "errors", "full", "money", "plugins", "realistic"] {
            same(loadSet(name), name)
        }
        // how long each takes on the largest set, for the record
        let L = loadSet("realistic")
        func ms(_ f: () -> Void) -> Double {
            let start = ContinuousClock.now
            for _ in 0..<20 { f() }
            let d = ContinuousClock.now - start
            return (Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18) * 1000 / 20
        }
        let before = ms { _ = Self.reference(L) }, now = ms { buildRates(L) }
        print(String(format: "rates on realistic: before %.2f ms, now %.2f ms", before, now))
    }

    /// pairs written both ways, a chain to the base, a rate replaced, one not reaching the base, a zero rate
    func testChainsAndReplacedRates() {
        let text = """
        option "operating_currency" "CNY"
        2025-01-01 open Assets:Cash
        2025-01-02 price USD 7.10 CNY
        2025-01-02 price HKD 0.91 CNY
        2025-01-03 price EUR 1.08 USD
        2025-01-03 price CNY 0.128 USD
        2025-01-04 price JPY 0.0067 USD
        2025-01-04 price XAU 2000 XAG
        2025-01-05 price HKD 0.92 CNY
        2025-01-05 price GBP 0 CNY
        2025-01-06 * "fx"
          Assets:Cash  100 USD @ 7.2 CNY
          Assets:Cash  -720 CNY
        """
        let L = loadLedger { _ in text }
        XCTAssertFalse(L.rates.isEmpty)
        same(L, "chains")
    }

    private func same(_ L: Ledger, _ name: String) {
        let want = Self.reference(L)
        XCTAssertEqual(Set(L.rates.keys), Set(want.keys), name)
        for (c, points) in want {
            let got = L.rates[c] ?? []
            XCTAssertEqual(got.map(\.date), points.map(\.date), "\(name) \(c)")
            XCTAssertEqual(got.map(\.v.bitPattern), points.map(\.v.bitPattern), "\(name) \(c)")
        }
    }

    static func reference(_ L: Ledger) -> [String: [RatePoint]] {
        struct Pair { let date: String; let base: String; let quote: String; let rate: Double }
        var pairs: [Pair] = []
        // (the prices implicit_prices adds come from the postings below)
        // a negative price is an error, never a rate
        for p in L.prices where !p.synthetic && p.number > 0 { pairs.append(Pair(date: p.date, base: p.currency ?? "", quote: p.quote ?? "", rate: p.number)) }
        for t in L.txns {
            for p in t.postings {
                // a per-unit price, or a total one (@@) over the units
                if let pr = p.price, let c = p.currency, let pc = pr.currency, c != pc,
                   (pr.number ?? pr.raw ?? 0) >= 0,
                   let n = pr.number ?? (pr.total ? pr.raw.flatMap { r in p.units.flatMap { u in u != 0 ? abs(r) / abs(u) : nil } } : nil), n != 0 {
                    pairs.append(Pair(date: t.date, base: c, quote: pc, rate: n))
                }
                if let cost = p.cost, let n = cost.number, n != 0, let c = p.currency, let cc = cost.currency, c != cc {
                    pairs.append(Pair(date: t.date, base: c, quote: cc, rate: n))
                }
            }
        }
        pairs = pairs.enumerated().sorted { a, b in a.element.date != b.element.date ? a.element.date < b.element.date : a.offset < b.offset }.map { $0.element }
        var latestKeys: [String] = []
        var latest: [String: Double] = [:]
        var series: [String: [RatePoint]] = [:]
        let base = L.base
        func solve() -> [(String, Double)] {
            var v: [String: Double] = [base: 1]
            var order = [base]
            var changed = true
            while changed {
                changed = false
                for k in latestKeys {
                    let parts = k.components(separatedBy: ">")
                    let a = parts[0], b = parts[1]
                    if v[b] != nil && v[a] == nil { v[a] = latest[k]! * v[b]!; order.append(a); changed = true }
                    else if v[a] != nil && v[b] == nil { v[b] = v[a]! / latest[k]!; order.append(b); changed = true }
                }
            }
            return order.map { ($0, v[$0]!) }
        }
        var i = 0
        while i < pairs.count {
            let d = pairs[i].date
            while i < pairs.count && pairs[i].date == d {
                let p = pairs[i]; i += 1
                if p.rate != 0 {
                    // one rate per pair of currencies, whichever way it was written: the latest wins
                    // (CNY @ 1.09 HKD after a price HKD 0.926 CNY means 1 HKD = 0.914 CNY from then on, as in Beancount)
                    let (a, b, r) = p.base < p.quote ? (p.base, p.quote, p.rate) : (p.quote, p.base, 1 / p.rate)
                    let k = a + ">" + b
                    if latest[k] == nil { latestKeys.append(k) }
                    latest[k] = r
                }
            }
            for (c, x) in solve() { series[c, default: []].append(RatePoint(date: d, v: x)) }
        }
        return series
    }
}
