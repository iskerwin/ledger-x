import XCTest
@testable import LedgerKit

/// LedgerKit built with adzuki (tools/adzuki/release.json pins the release): what the adapter adds to adzuki's reading
/// (includes, the app's words for errors). What a ledger comes to is checked against Beancount in GoldenTests.
final class AdzukiLoadTests: XCTestCase {
    /// the library linked is the one release.json names
    func testLinked() throws {
        let root = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let pinned = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("tools/adzuki/release.json")))
        XCTAssertEqual((pinned as? [String: String])?["tag"], "v" + adzukiVersion())
    }

    /// as `loadSet`: no file list, so includes are read by name
    func testIncludesWithoutAFileList() {
        let dir = fixtureURL("realistic")
        let L = loadLedgerAdzuki(root: "main.bean") { try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8) }
        XCTAssertEqual(L.files, loadSet("realistic").files)
        XCTAssertEqual(L.txns.count, Self.load("realistic").txns.count)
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

    /// a fixture read with the list of its files
    static func load(_ name: String) -> Ledger {
        let dir = fixtureURL(name)
        let files = ((try? FileManager.default.subpathsOfDirectory(atPath: dir.path)) ?? []).filter {
            var d: ObjCBool = false
            return FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path, isDirectory: &d) && !d.boolValue
        }
        let read = { (p: String) in try String(contentsOf: dir.appendingPathComponent(p), encoding: .utf8) }
        return loadLedgerAdzuki(root: "main.bean", listFiles: { files }, readFile: read)
    }
}
