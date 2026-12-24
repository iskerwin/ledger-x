import Foundation
import XCTest
@testable import LedgerKit

/// The ledger kept loaded between saves: after each change, a load through the session must give what a full load
/// of the same files gives (entries with their text and lines, postings as booked, errors, balance assertions,
/// final balances and lots); each entry compared field by field.
final class LedgerSessionTests: XCTestCase {
    /// every stored field, nested, as text; a dictionary's entries sorted (`dump` shows them in whatever order that
    /// instance holds them, which differs between equal dictionaries)
    static func fields(_ x: Any) -> String {
        let m = Mirror(reflecting: x)
        if m.children.isEmpty { return String(describing: x) }
        let parts = m.children.map { c in "\(c.label ?? "")=\(fields(c.value))" }
        return "{" + (m.displayStyle == .dictionary || m.displayStyle == .set ? parts.sorted() : parts).joined(separator: ",") + "}"
    }

    static func describe(_ L: Ledger) -> [String] {
        // every stored field of each entry and its postings (Mirror), so a field the session forgets to carry shows
        var out: [String] = L.entries.map { (e: Entry) -> String in
            Self.fields(e)
        }
        out += L.txns.map { (e: Entry) -> String in
            "txn " + Self.fields(e)
        }
        out += L.errors.map { "error \($0.file ?? ""):\($0.line ?? 0) \($0.soft) \($0.msg)" }
        out += L.balanceResults.map { "balance \($0.entry.date) \($0.entry.account ?? "") \($0.ok) \($0.got)" }
        for (a, cs) in L.final.sorted(by: { $0.key < $1.key }) {
            let units: [String] = cs.sorted(by: { $0.key < $1.key }).map { "\($0.key) \($0.value)" }
            out.append("final \(a) " + units.joined(separator: " "))
        }
        for (a, lots) in L.inventory.sorted(by: { $0.key < $1.key }) {
            let held: [String] = lots.map { "\($0.units) \($0.currency) \($0.cost?.number ?? 0)" }
            out.append("lots \(a) " + held.joined(separator: " "))
        }
        return out
    }

    func testEachLoadIsAFullLoad() throws {
        let dir = fixtureURL("realistic")
        var files: [String: String] = [:]
        // folderFiles lists the folders too
        for f in folderFiles(dir) {
            var isDir: ObjCBool = false
            let url = dir.appendingPathComponent(f)
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { continue }
            files[f] = try String(contentsOf: url, encoding: .utf8)
        }
        let session = LedgerSession()
        func check(_ what: String, line: UInt = #line) {
            let snapshot = files
            let kept = session.load(listFiles: { Array(snapshot.keys) }) { p in
                guard let t = snapshot[p] else { throw CocoaError(.fileNoSuchFile) }
                return t
            }
            let full = loadLedgerAdzuki(listFiles: { Array(snapshot.keys) }) { p in
                guard let t = snapshot[p] else { throw CocoaError(.fileNoSuchFile) }
                return t
            }
            let a = Self.describe(kept), b = Self.describe(full)
            XCTAssertEqual(a.count, b.count, what, line: line)
            for (x, y) in zip(a, b) where x != y { XCTFail("\(what): \(x) ≠ \(y)", line: line); break }
        }
        let j = "journals/2026.bean"
        check("first load")
        check("nothing changed")
        let last = files[j]!.range(of: "45.50 CNY\n  Assets:EWallet:Alipay                              -45.50 CNY", options: .backwards)!
        files[j]!.replaceSubrange(last, with: "46.50 CNY\n  Assets:EWallet:Alipay                              -46.50 CNY")
        check("an amount changed")
        print("assembly after an amount changed: " + session.lastStages.map { "\($0.0) \(String(format: "%.1f", $0.1 * 1000)) ms" }.joined(separator: ", "))
        files[j]! += "\n2026-10-09 * \"Shop\" \"unbalanced\"\n  Expenses:Shopping:Household  1.00 CNY\n  Assets:EWallet:Alipay  -2.00 CNY\n"
        check("an unbalanced entry added")
        files["journals/2024.bean"] = "2024-01-15 * \"Early\" \"rebooks from here\"\n  Expenses:Shopping:Household  3.00 CNY\n  Assets:EWallet:Alipay\n\n" + files["journals/2024.bean"]!
        check("an early entry inserted")
        files[j]! += "2026-10-10 * \"Shop\" \"unclosed\n  Expenses:Shopping:Household  1.00 CNY\n  Assets:EWallet:Alipay\n"
        check("a quote left open")
        files[j] = String(files[j]!.dropLast(94))
        check("the quote's entry removed")
        files["journals/2027.bean"] = "2027-01-01 * \"New\" \"year\"\n  Expenses:Shopping:Household  2.00 CNY\n  Assets:EWallet:Alipay\n"
        files["main.bean"]! += "include \"journals/2027.bean\"\n"
        check("a new file and its include")
        files["main.bean"] = files["main.bean"]!.replacingOccurrences(of: "option \"booking_method\" \"FIFO\"", with: "option \"booking_method\" \"LIFO\"")
        check("the booking method changed")
        files.removeValue(forKey: "journals/2027.bean")
        check("a file gone")
    }

    /// the check before a save loads the ledger as it will be, and going back leaves it as it was
    func testBackAndForth() throws {
        let start = "2026-01-01 open Assets:Cash\n2026-01-01 open Expenses:Food\n2026-02-01 * \"tea\"\n  Expenses:Food  5 CNY\n  Assets:Cash\n"
        var op = Op(kind: .insert, path: "main.bean")
        op.date = "2026-01-15"; op.text = "2026-01-15 * \"rice\"\n  Expenses:Food  7 CNY\n  Assets:Cash"
        let session = LedgerSession()
        func load(_ ops: [Op], with s: LedgerSession) -> [String] {
            Self.describe(s.load(listFiles: { ["main.bean"] }) { p in try applyOps(start, path: p, ops: ops) })
        }
        for ops in [[], [op], [op], [], [op]] {
            XCTAssertEqual(load(ops, with: session), load(ops, with: LedgerSession()))
        }
        XCTAssertNotEqual(load([], with: session), load([op], with: session))
    }

    /// a file the session could not read (not downloaded yet) is read again once it can be
    func testAFileThatCouldNotBeReadIsReadAgain() {
        var ready = false
        let files = ["main.bean": "include \"a.bean\"\n2026-01-01 open Assets:Cash\n", "a.bean": "2026-01-01 open Assets:Bank\n"]
        let session = LedgerSession()
        func load() -> Ledger {
            session.load(listFiles: { Array(files.keys) }) { p in
                if p == "a.bean" && !ready { throw CocoaError(.fileReadNoPermission) }
                return files[p]!
            }
        }
        XCTAssertNil(load().accounts["Assets:Bank"])
        ready = true
        XCTAssertNotNil(load().accounts["Assets:Bank"])
    }
}
