import XCTest
@testable import LedgerKit

/// LedgerKit built with adzuki (tools/adzuki/release.json pins the release), and the ledger it reads as LedgerKit's
/// `Ledger` set beside LedgerKit's own reading of the same fixtures, field by field
final class AdzukiLoadTests: XCTestCase {
    func testLinked() {
        XCTAssertEqual(adzukiVersion(), "0.2.0")
    }

    static let sets = ["full", "errors", "realistic", "plugins", "docs", "money"]

    static func load(_ name: String, adzuki: Bool) -> Ledger {
        let dir = fixtureURL(name)
        let files = ((try? FileManager.default.subpathsOfDirectory(atPath: dir.path)) ?? []).filter {
            var d: ObjCBool = false
            return FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path, isDirectory: &d) && !d.boolValue
        }
        let read = { (p: String) in try String(contentsOf: dir.appendingPathComponent(p), encoding: .utf8) }
        return adzuki ? loadLedgerAdzuki(root: "main.bean", listFiles: { files }, readFile: read)
                      : loadLedger(root: "main.bean", listFiles: { files }, readFile: read)
    }

    static func n(_ x: Double?) -> String { x.map { String(format: "%.6f", $0) } ?? "-" }

    /// Left out, where Beancount's answer is taken: the places of an amount it filled in (its decimal, not
    /// LedgerKit's guess) and the date of the lot a reduction took from (Beancount gives it, LedgerKit left it empty).
    static func posting(_ p: Posting, synthetic: Bool) -> String {
        let filled = p.interpolated || synthetic
        var s = [p.flag ?? "", p.account, n(p.units), p.currency ?? "", filled ? "" : "d\(p.digits.map(String.init) ?? "-")",
                 p.interpolated ? "auto" : ""]
        if let c = p.cost {
            s += ["{\(c.totalBraces ? "{" : "")\(c.raw)}", n(c.number), c.currency ?? "", p.booked == nil ? c.date ?? "" : "", c.label ?? "",
                  c.interpolated ? "ci" : "", p.augment ? "aug" : "", p.booked.map { "booked\($0.count)" } ?? ""]
        }
        if let pr = p.price { s += ["@\(pr.total ? "@" : "")", n(pr.number), n(pr.raw), pr.currency ?? "", pr.interpolated ? "pi" : ""] }
        s += p.meta.items.map { "\($0.0)=\($0.1.display)" }
        return s.joined(separator: " ")
    }

    static func entry(_ e: Entry) -> [String] {
        var s = ["\(e.type) \(e.date) \(e.file):\(e.line) [\(e.startLine)-\(e.endLine)]\(e.synthetic ? " synthetic" : "")",
                 "meta " + e.meta.items.map { "\($0.0)=\($0.1.display)" }.joined(separator: " ")]
        switch e.type {
        case .txn:
            // a pad's narration: Beancount's numbers have no thousands separator
            s.append("\(e.flag) \(e.hasPayee ? "payee:" + e.payee : "-") | \(e.synthetic ? "" : e.narration) #\(e.tags.joined(separator: ",")) ^\(e.links.joined(separator: ","))")
            s += e.postings.map { posting($0, synthetic: e.synthetic) }
        default:
            s.append([e.account, e.source, e.currency, e.quote, e.path, e.name, e.eventDescription, e.comment, e.query, e.booking]
                .map { $0 ?? "" }.joined(separator: "|") + " \(e.currencies) \(n(e.number)) d\(e.digits) \(n(e.tolerance)) \(e.values.map(\.display))")
        }
        return s
    }

    /// what differs between LedgerKit's reading of a fixture set and adzuki's, as lines
    static func differences(_ name: String) -> [String] {
        let a = load(name, adzuki: false), b = load(name, adzuki: true)
        var out: [String] = []
        func cmp(_ what: String, _ x: [String], _ y: [String]) {
            if x == y { return }
                let diff = y.difference(from: x)
            for c in diff.prefix(30) {
                switch c {
                case .remove(_, let v, _): out.append("\(name) \(what) - \(v)")
                case .insert(_, let v, _): out.append("\(name) \(what) + \(v)")
                }
            }
            if diff.count > 30 { out.append("\(name) \(what): \(diff.count - 30) more") }
        }
        // entries one to one, by kind and where they are
        func pair(_ what: String, _ x: [Entry], _ y: [Entry]) {
            func key(_ e: Entry) -> String { "\(e.type) \(e.date) \(e.file):\(e.line)\(e.synthetic ? " synthetic" : "")" }
            var ys: [String: [Entry]] = [:]
            for e in y { ys[key(e), default: []].append(e) }
            for e in x {
                guard var list = ys[key(e)], !list.isEmpty else { out.append("\(name) \(what) only LedgerKit: \(key(e))"); continue }
                let f = list.removeFirst(); ys[key(e)] = list
                let l1 = entry(e), l2 = entry(f)
                for i in 0..<max(l1.count, l2.count) where (i < l1.count ? l1[i] : "") != (i < l2.count ? l2[i] : "") {
                    out.append("\(name) \(what) \(key(e))\n    kit:    \(i < l1.count ? l1[i] : "—")\n    adzuki: \(i < l2.count ? l2[i] : "—")")
                }
            }
            for (k, rest) in ys where !rest.isEmpty { out.append("\(name) \(what) only adzuki: \(k) ×\(rest.count)") }
        }
        pair("entry", a.entries, b.entries)
        pair("txn", a.txns.filter(\.synthetic), b.txns.filter(\.synthetic))
        cmp("txn order", a.txns.map { "\($0.date) \($0.file):\($0.line)" }, b.txns.map { "\($0.date) \($0.file):\($0.line)" })
        cmp("entry order", a.entries.map { "\($0.type) \($0.file):\($0.line)" }, b.entries.map { "\($0.type) \($0.file):\($0.line)" })
        pair("price", a.prices, b.prices)
        pair("document", a.documents, b.documents)
        func final(_ L: Ledger) -> [String] { L.final.flatMap { acct, cs in cs.map { "\(acct) \($0.key) \(n($0.value))" } }.sorted() }
        cmp("final", final(a), final(b))
        func inv(_ L: Ledger) -> [String] {
            L.inventory.flatMap { acct, lots in lots.map { l in
                "\(acct) \(n(l.units)) \(l.currency) \(l.cost.map { "{\(n($0.number)) \($0.currency ?? "") \($0.date ?? "") \($0.label ?? "")}" } ?? "")"
            } }.sorted()
        }
        cmp("inventory", inv(a), inv(b))
        cmp("balances", a.balanceResults.map { "\($0.entry.date) \($0.entry.account ?? "") \($0.ok) \(n($0.got))" },
            b.balanceResults.map { "\($0.entry.date) \($0.entry.account ?? "") \($0.ok) \(n($0.got))" })
        func accts(_ L: Ledger) -> [String] {
            L.accounts.values.map { "\($0.name) \($0.open ?? "") \($0.close ?? "") \($0.currencies) \($0.booking ?? "") \($0.implicit)" }.sorted()
        }
        cmp("accounts", accts(a), accts(b))
        cmp("commodities", a.commodities.keys.sorted(), b.commodities.keys.sorted())
        cmp("files", a.files, b.files)
        // as LedgerKit reads them: an option not written is Beancount's default
        for (k, d) in [("operating_currency", nil), ("booking_method", "STRICT"), ("documents", nil),
                       ("inferred_tolerance_default", nil), ("inferred_tolerance_multiplier", "0.5")] as [(String, String?)] {
            func v(_ L: Ledger) -> [String] { (L.options[k].flatMap { $0.isEmpty ? nil : $0 } ?? (d.map { [$0] } ?? [])).map { $0 ?? "nil" } }
            cmp("option \(k)", v(a), v(b))
        }
        cmp("plugins", a.plugins.map { "\($0.0 ?? "") \($0.1 ?? "")" }, b.plugins.map { "\($0.0 ?? "") \($0.1 ?? "")" })
        // which lines have an error (the text is mapped later)
        func lines(_ L: Ledger) -> [String] { Set(L.errors.filter { !$0.soft }.map { "\($0.file ?? "-"):\($0.line ?? 0)" }).sorted() }
        let la = Set(lines(a)), lb = Set(lines(b))
        for x in a.errors where !x.soft && !lb.contains("\(x.file ?? "-"):\(x.line ?? 0)") { out.append("\(name) error only LedgerKit \(x.file ?? "-"):\(x.line ?? 0) \(x.msg)") }
        for x in b.errors where !la.contains("\(x.file ?? "-"):\(x.line ?? 0)") { out.append("\(name) error only adzuki \(x.file ?? "-"):\(x.line ?? 0) \(x.msg)") }
        // each entry's text is its lines in the file
        var texts: [String: [String]] = [:]
        for e in b.entries + b.txns where e.startLine >= 0 {
            let ls = texts[e.file] ?? (try? String(contentsOf: fixtureURL(name).appendingPathComponent(e.file), encoding: .utf8))
                .map { $0.components(separatedBy: "\n") } ?? []
            texts[e.file] = ls
            let want = e.endLine < ls.count ? ls[e.startLine...e.endLine].joined(separator: "\n") : "?"
            if e.src != want { out.append("\(name) src \(e.file):\(e.line) [\(e.startLine)-\(e.endLine)]") }
        }
        return out
    }

    /// where Beancount's answer is not LedgerKit's: a transaction it cannot book is left out (AVERAGE is not
    /// supported; no lot to reduce), so the totals after it differ; errors are compared by position once their
    /// messages are mapped (M2 step 3)
    static let known = ["full entry txn 2020-01-05 main.bean:45", "errors entry txn 2020-01-06 main.bean:13",
                        "full final ", "full inventory ", "errors final ", "errors inventory ",
                        "full error only ", "errors error only ", "plugins error only "]

    func testSameAsLedgerKit() {
        var all: [String] = []
        for s in Self.sets { all += Self.differences(s).filter { d in !Self.known.contains { d.hasPrefix($0) } } }
        print("ADZUKI-DIFF \(all.count)")
        for d in all { print("ADZUKI-DIFF " + d) }
        XCTAssertEqual(all, [], "adzuki's ledger differs from LedgerKit's: see ADZUKI-DIFF")
    }
}
