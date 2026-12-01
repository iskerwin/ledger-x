import XCTest
@testable import LedgerKit

/// LedgerKit built with adzuki (tools/adzuki/release.json pins the release), and the ledger it reads as LedgerKit's
/// `Ledger` set beside LedgerKit's own reading of the same fixtures, field by field
final class AdzukiLoadTests: XCTestCase {
    func testLinked() {
        XCTAssertEqual(adzukiVersion(), "0.2.0")
    }

    static let sets = ["full", "errors", "realistic", "plugins", "docs", "money"]

    /// as `loadSet`: no file list, so includes are read by name
    func testIncludesWithoutAFileList() {
        let dir = fixtureURL("realistic")
        let L = loadLedgerAdzuki(root: "main.bean") { try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8) }
        XCTAssertEqual(L.files, loadSet("realistic").files)
        XCTAssertEqual(L.txns.count, Self.load("realistic", adzuki: false).txns.count)
    }

    /// `**/` in an include is any number of folders, none too, as Beancount globs (checked with Beancount 3.2.0:
    /// `more/**/*.bean` reads more/top.bean and more/x/deep.bean); hidden names only by a pattern that names them
    func testIncludeWildcards() {
        let files: [String: String] = [
            "main.bean": "include \"accounts.bean\"\ninclude \"more/**/*.bean\"\n",
            "accounts.bean": "2025-01-01 open Assets:Bank CNY\n2025-01-01 open Expenses:Food\n",
            "more/x/deep.bean": "2026-06-01 * \"c\"\n  Expenses:Food  3.00 CNY\n  Assets:Bank\n",
            "more/top.bean": "2026-07-01 * \"d\"\n  Expenses:Food  4.00 CNY\n  Assets:Bank\n",
            "more/.hidden/x.bean": "2026-08-01 * \"e\"\n  Expenses:Food  5.00 CNY\n  Assets:Bank\n",
        ]
        let L = loadLedgerAdzuki(root: "main.bean", listFiles: { Array(files.keys) }) { p in
            guard let t = files[p] else { throw NSError(domain: "x", code: 1) }
            return t
        }
        XCTAssertEqual(L.errors.map(\.msg), [])
        XCTAssertEqual(L.txns.map(\.narration).sorted(), ["c", "d"])
    }

    static func adzuki(_ text: String) -> Ledger {
        loadLedgerAdzuki(root: "main.bean", listFiles: { ["main.bean"] }) { _ in text }
    }

    /// Beancount's errors in the app's words, one ledger each; a release whose wording changed fails here
    func testErrorsInTheAppsWords() {
        let opens = "2026-01-01 open Assets:Cash CNY\n2026-01-01 open Expenses:Food\n"
        let spend = "2026-01-02 * \"x\"\n  Expenses:Food  10.00 CNY\n  Assets:Cash\n"
        // an error holds its entry weakly: the ledgers stay while they're looked at
        var kept: [Ledger] = []
        func errors(_ text: String) -> [LedgerError] { let L = Self.adzuki(text); kept.append(L); return L.errors.filter { !$0.soft } }
        func said(_ text: String) -> [String] { errors(text).map(\.msg) }

        let unknown = errors("2026-01-01 open Assets:Cash\n" + spend)
        XCTAssertEqual(unknown.map(\.msg), [Said.notOpened("Expenses:Food")])
        XCTAssertEqual(unknown.map(\.accountMisuse), [true])
        XCTAssertEqual(unknown.first?.entry?.type, .txn)
        XCTAssertEqual(said("2026-01-01 open Assets:Cash\n2026-02-01 open Expenses:Food\n" + spend), [Said.notOpenUntil("Expenses:Food", "2026-02-01")])
        XCTAssertEqual(said(opens + "2026-01-01 close Expenses:Food\n" + spend), [Said.closed("Expenses:Food", "2026-01-01")])
        let currency = errors(opens + spend.replacingOccurrences(of: "CNY", with: "USD"))
        XCTAssertEqual(currency.map(\.msg), [Said.notAllowed("Assets:Cash", "USD")])
        XCTAssertEqual(currency.map(\.accountMisuse), [true])
        XCTAssertEqual(said(opens + "2026-01-01 open Expenses:Food\n"), [Said.openedTwice("Expenses:Food")])
        XCTAssertEqual(said(opens + "2026-01-03 close Assets:Bank\n"), [Said.closingUnopened("Assets:Bank")])
        XCTAssertEqual(said(opens + "2026-01-02 * \"x\"\n  Expenses:Food  10.00 CNY\n  Assets:Cash  -9.00 CNY\n"), [Said.unbalanced("1.00 CNY")])

        let failed = errors(opens + spend + "2026-01-03 balance Assets:Cash  5.00 CNY\n")
        XCTAssertEqual(failed.map(\.msg), [Said.balanceFailed("Assets:Cash", expected: "5.00 CNY", got: "-10.00", diff: "-15.00")])
        XCTAssertEqual(failed.map(\.balanceFailed), [true])
        XCTAssertEqual(said(opens + "2026-01-01 open Equity:Opening\n2026-01-02 pad Assets:Cash Equity:Opening\n"), [Said.padUnused("Assets:Cash")])

        let commodity = errors("plugin \"beancount.plugins.check_commodity\"\n" + opens + spend)
        XCTAssertEqual(commodity.map(\.msg), [Said.missingCommodity("CNY")])
        XCTAssertEqual(commodity.first?.fix, .declareCommodity("CNY"))
        XCTAssertEqual(commodity.first?.entry?.type, .open, "on the first entry that uses it")

        let twice = errors("plugin \"beancount.plugins.noduplicates\"\n" + opens + spend + spend)
        XCTAssertEqual(twice.map(\.msg), [tr("与 main.bean:4 的指令完全相同（noduplicates）", "Exactly the same as the directive at main.bean:4 (noduplicates)")])
        XCTAssertEqual(twice.first?.line, 7)
        let leaf = errors("plugin \"beancount.plugins.leafonly\"\n" + opens + "2026-01-01 open Expenses:Food:Fruit\n" + spend)
        XCTAssertEqual(leaf.map(\.msg), [Said.leafOnly("Expenses:Food")])
        XCTAssertEqual(leaf.first?.entry?.type, .open)

        XCTAssertEqual(said("2026-01-01 open Assets:USD\n2026-01-01 open Assets:Cash\n2026-01-02 * \"x\"\n  Assets:USD  1.00 USD @ -7 CNY\n  Assets:Cash  -7.00 CNY\n"),
                       [Said.negativePrice("-7 CNY")])
        XCTAssertEqual(said("2026-01-01 open Assets:S\n2026-01-01 open Assets:Cash\n2026-01-01 * \"buy\"\n  Assets:S  1 HOOL {10 USD}\n  Assets:Cash  -10 USD\n2026-01-02 * \"sell\"\n  Assets:S  -1 HOOL {20 USD}\n  Assets:Cash  20 USD\n"),
                       [Said.noLot("Assets:S", "HOOL", "20 USD")])
        // a quote left open runs to the next one (Beancount 3.2.3: Invalid token: 'Shop"')
        XCTAssertTrue(said(opens + "2026-01-02 * \"Shop\" \"Unclosed\n  Expenses:Food  1.00 CNY\n  Assets:Cash\n" + spend.replacingOccurrences(of: "\"x\"", with: "\"Shop\" \"After\""))
            .contains(Said.unrecognized("Shop\"")))
    }

    /// documents folders the app cannot look through are what it cannot do, not faults in the ledger
    func testDocumentsFoldersOutOfReach() {
        let text = "option \"documents\" \"docs\"\noption \"documents\" \"/Users/me/docs\"\n"
        let unlisted = loadLedgerAdzuki(root: "main.bean") { p in
            guard p == "main.bean" else { throw CocoaError(.fileNoSuchFile) }
            return text
        }.errors
        XCTAssertEqual(Set(unlisted.map(\.msg)), [Said.documentsUnlisted(), Said.documentsAbsolute("/Users/me/docs")])
        XCTAssertTrue(unlisted.allSatisfy(\.soft))
        let listed = Self.adzuki(text).errors
        XCTAssertEqual(listed.filter { !$0.soft }.map(\.msg), [Said.documentFolderMissing("docs")])
    }

    /// an include that reads nothing is an error; a wildcard with no file list to match is what the app cannot do
    func testIncludesThatReadNothing() {
        let text = "include \"gone.bean\"\ninclude \"j/*.bean\"\n"
        let listed = Self.adzuki(text).errors
        XCTAssertEqual(listed.filter { !$0.soft }.map(\.msg), [Said.includeNoMatch("gone.bean"), Said.includeNoMatch("j/*.bean")])
        let unlisted = loadLedgerAdzuki(root: "main.bean") { p in
            guard p == "main.bean" else { throw CocoaError(.fileNoSuchFile) }
            return text
        }.errors
        XCTAssertEqual(unlisted.filter { !$0.soft }.map(\.msg), [Said.includeNoMatch("gone.bean")])
        XCTAssertEqual(unlisted.filter(\.soft).map(\.msg), [Said.includeUnexpanded("j/*.bean")])
    }

    /// the pre-save check reports a new error on a balance directive other than the assertion failing
    func testAnAccountMisusedByABalanceIsReportedBeforeSaving() {
        let before = Self.adzuki("2026-01-01 open Assets:Cash CNY\n")
        let after = Self.adzuki("2026-01-01 open Assets:Cash CNY\n2026-01-03 balance Assets:Bank  0.00 CNY\n")
        let issues = reviewChange(before: before, after: after)
        XCTAssertEqual(issues.map(\.title), [Said.notOpened("Assets:Bank")])
        XCTAssertEqual(issues.map(\.blocking), [true])
    }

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
        cmp("price order", a.prices.map { "\($0.date) \($0.currency ?? "") \(n($0.number)) \($0.quote ?? "")" },
            b.prices.map { "\($0.date) \($0.currency ?? "") \(n($0.number)) \($0.quote ?? "")" })
        func rates(_ L: Ledger) -> [String] { L.rates.flatMap { c, pts in pts.map { "\(c) \($0.date) \(n($0.v))" } }.sorted() }
        cmp("rates", rates(a), rates(b))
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
        // which lines have an error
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

    /// Where Beancount's answer is not LedgerKit's, each checked with Beancount 3.2.0: a transaction it cannot book
    /// (AVERAGE is not supported; no lot to reduce) keeps no postings, so the totals after it differ; and the errors
    /// that are only on one side, by position, with the text the app shows.
    static let unbooked = ["full entry txn 2020-01-05 main.bean:45\n", "errors entry txn 2020-01-06 main.bean:13\n"]
    static let known: Set<String> = [
        "full final - Income:Gain USD -895.000000",
        "full final - Assets:Broker:Cash USD -1805.000000",
        "full final - Assets:Broker:Avg HOOL 10.000000",
        "full final + Assets:Broker:Avg HOOL 20.000000",
        "full final + Assets:Broker:Cash USD -3105.000000",
        "full final + Income:Gain USD -695.000000",
        "full inventory - Income:Gain -895.000000 USD ",
        "full inventory - Assets:Broker:Cash -1805.000000 USD ",
        "full inventory + Assets:Broker:Avg 10.000000 HOOL {100.000000 USD 2020-01-04 }",
        "full inventory + Assets:Broker:Cash -3105.000000 USD ",
        "full inventory + Income:Gain -695.000000 USD ",
        "full error only adzuki main.bean:14 Invalid account name: Assets:钱包:微信",
        "full error only adzuki main.bean:64 Invalid account name: Assets:钱包:微信",
        "full error only adzuki main.bean:45 AVERAGE method is not supported",
        "full error only adzuki main.bean:72 票据文件不存在：/docs/x.pdf",
        "full error only adzuki main.bean:68 Duplicate balance assertion with different amounts",
        "errors final - Assets:S HOOL 0.000000",
        "errors final - Assets:A USD 20.000000",
        "errors final + Assets:A USD 0.000000",
        "errors final + Assets:S HOOL 1.000000",
        "errors inventory - Assets:S -1.000000 HOOL ",
        "errors inventory - Assets:A 20.000000 USD ",
        "errors inventory + Assets:A 0.000000 USD ",
        "errors error only adzuki main.bean:13 Assets:S 找不到匹配的 HOOL 批次 {20 USD}",
        "errors rates - CNY 2020-01-06 1.000000",
        "plugins error only LedgerKit main.bean:27 Assets:Savings 下面还有子账户，不能直接记账（leafonly）"
    ]

    func testSameAsLedgerKit() {
        var all: [String] = []
        for s in Self.sets {
            all += Self.differences(s).filter { d in
                !Self.known.contains(d) && !(Self.unbooked.contains { d.hasPrefix($0) } && d.hasSuffix("adzuki: —"))
            }
        }
        print("ADZUKI-DIFF \(all.count)")
        for d in all { print("ADZUKI-DIFF " + d) }
        XCTAssertEqual(all, [], "adzuki's ledger differs from LedgerKit's: see ADZUKI-DIFF")
    }
}
