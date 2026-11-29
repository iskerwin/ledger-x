import XCTest
@testable import LedgerKit

/// Beancount syntax the app has to read like bean-check does
final class SyntaxTests: XCTestCase {
    func testTagsAndLinksOnTheirOwnLine() {
        let L = loadLedger(root: "main.bean") { _ in """
        2026-01-01 open Assets:Bank CNY
        2026-01-01 open Expenses:Food

        2026-10-01 * "饭店" "午饭" #lunch
          #trip ^reimburse-co-20261001
          #lunch
          Expenses:Food  30.00 CNY
          Assets:Bank

        """ }
        XCTAssertTrue(L.errors.isEmpty, L.errors.map { $0.msg }.joined(separator: "; "))
        let t = L.txns.last!
        XCTAssertEqual(t.tags, ["lunch", "trip"])
        XCTAssertEqual(t.links, ["reimburse-co-20261001"])
        XCTAssertEqual(t.postings.count, 2)
    }

    /// Inside quotes Beancount 3.2.0 reads \" as a quote, \\ as a backslash, \n \t \r \f \b as those control
    /// characters and any other backslash pair as its second character (the narration below is `say "hi" a\b tab`,
    /// a tab, `x`; `\a` is `a`). Before, LedgerKit kept every pair but \" as written.
    func testEscapesReadAsBeancount() {
        let L = loadLedger(root: "main.bean") { _ in #"""
        2026-01-01 open Assets:Bank CNY
        2026-01-01 open Expenses:Food
        2026-01-02 * "Pay\"ee" "say \"hi\" a\\b tab\tx"
          Expenses:Food  1.00 CNY
          Assets:Bank
        2026-01-03 note Assets:Bank "n\n r\r f\f b\b a\a sp\ end"
        """# }
        XCTAssertTrue(L.errors.isEmpty, L.errors.map { $0.msg }.joined(separator: "; "))
        XCTAssertEqual(L.txns.first?.payee, "Pay\"ee")
        XCTAssertEqual(L.txns.first?.narration, "say \"hi\" a\\b tab\tx")
        XCTAssertEqual(L.notes.first?.comment, "n\n r\r f\u{0C} b\u{08} aa sp end")
    }

    /// What the app writes reads back as it was typed: a backslash used to be written bare, and Beancount drops it
    /// (`"C:\files"` reads `C:files`)
    func testTextWrittenReadsBack() {
        XCTAssertEqual(quoted(#"C:\files "x""#), #""C:\\files \"x\"""#)
        for s in [#"C:\files"#, #"a\b"#, #"\"#, "tab\tx", "two\nlines", #"q"x"#, #"\""#, "\u{0C}\u{08}\r"] {
            let L = loadLedger(root: "main.bean") { _ in "2026-01-01 open Assets:Bank\n2026-01-02 note Assets:Bank \(quoted(s))\n" }
            XCTAssertEqual(L.notes.first?.comment, s, quoted(s))
            XCTAssertEqual(unquote(quoted(s)), s)
        }
    }

    /// A lot's label may hold an escaped quote, a comma or a brace (bean-check 3 reads the labels `a"b, c` and `x}y`);
    /// the posting was dropped as unreadable
    func testCostLabelsWithQuotesCommasAndBraces() {
        let L = loadLedger(root: "main.bean") { _ in #"""
        2026-01-01 open Assets:Broker
        2026-01-01 open Equity:Opening
        2026-01-02 * "buy"
          Assets:Broker  10 STK {5 USD, "a\"b, c"}
          Equity:Opening
        2026-01-03 * "buy"
          Assets:Broker  10 STK {6 USD, "x}y"}
          Equity:Opening
        """# }
        XCTAssertTrue(L.errors.isEmpty, L.errors.map { $0.msg }.joined(separator: "; "))
        let costs = L.txns.map { $0.postings.first?.cost }
        XCTAssertEqual(costs.map { $0?.label }, [#"a"b, c"#, "x}y"])
        XCTAssertEqual(costs.map { $0?.perUnit }, [5, 6])
        XCTAssertEqual(costs.map { $0?.currency }, ["USD", "USD"])
    }

    /// Metadata after a posting is that posting's, however deep it is indented (bean-check 3: `lesskey` and `samekey`
    /// on the postings above them, `txnkey` on the transaction); it went to the transaction unless indented deeper
    func testMetadataAfterAPostingIsThePostings() {
        let L = loadLedger(root: "main.bean") { _ in """
        2026-01-01 open Assets:Bank
        2026-01-01 open Expenses:Food
        2026-01-02 * "meta"
          txnkey: "t"
            Expenses:Food  1.00 CNY
          lesskey: "l"
            Assets:Bank  -1.00 CNY
            samekey: "s"
        """ }
        XCTAssertTrue(L.errors.isEmpty, L.errors.map { $0.msg }.joined(separator: "; "))
        let t = L.txns[0]
        XCTAssertEqual(t.meta.items.map(\.0), ["txnkey"])
        XCTAssertEqual(t.postings.map { $0.meta.items.map(\.0) }, [["lesskey"], ["samekey"]])
    }

    /// A negative price is an error in Beancount, and it is never used to convert. Beancount 3.2.3 reports the `@ -7`
    /// posting ("Negative prices are not allowed", line 5) and the transaction it leaves out of balance (line 4); the
    /// price directive itself it reads without an error
    func testNegativePricesAreErrorsAndNotUsed() {
        let L = loadLedger(root: "main.bean") { _ in """
        2026-01-01 open Assets:Bank
        2026-01-01 open Assets:USD
        2026-01-01 price USD  -7 CNY
        2026-01-02 * "neg at"
          Assets:USD  1.00 USD @ -7 CNY
          Assets:Bank  7.00 CNY
        """ }
        XCTAssertEqual(L.errors.filter { !$0.soft }.map(\.line), [5, 4])
        XCTAssertNil(toCNY(L, 1, "USD"))
    }

    /// A pad counts only when it fills a difference (bean-check 3: "Unused Pad entry" for the pad whose balance was
    /// already right, and for the one a later pad took over from); only the one with no assertion after it was told
    func testUnusedPadsAreReported() {
        let L = loadLedger(root: "main.bean") { _ in """
        2026-01-01 open Assets:Bank
        2026-01-01 open Equity:Opening
        2026-01-02 pad Assets:Bank Equity:Opening
        2026-01-03 balance Assets:Bank  0.00 CNY
        2026-01-04 pad Assets:Bank Equity:Opening
        2026-01-05 pad Assets:Bank Equity:Opening
        2026-01-06 balance Assets:Bank  10.00 CNY
        2026-01-07 pad Assets:Bank Equity:Opening
        """ }
        XCTAssertEqual(L.errors.map(\.line), [3, 5, 8])
        XCTAssertEqual(L.final["Assets:Bank"]?["CNY"], 10)
    }

    func testIncludeWildcards() {
        let files: [String: String] = [
            "main.bean": "include \"accounts.bean\"\ninclude \"journals/*.bean\"\ninclude \"more/**/*.bean\"\n",
            "accounts.bean": "2025-01-01 open Assets:Bank CNY\n2025-01-01 open Expenses:Food\n",
            "journals/2025.bean": "2025-05-01 * \"a\"\n  Expenses:Food  1.00 CNY\n  Assets:Bank\n",
            "journals/2026.bean": "2026-05-01 * \"b\"\n  Expenses:Food  2.00 CNY\n  Assets:Bank\n",
            "journals/notes.txt": "not a ledger",
            "more/x/deep.bean": "2026-06-01 * \"c\"\n  Expenses:Food  3.00 CNY\n  Assets:Bank\n",
            "more/top.bean": "2026-07-01 * \"d\"\n  Expenses:Food  4.00 CNY\n  Assets:Bank\n",
        ]
        let L = loadLedger(root: "main.bean", listFiles: { Array(files.keys) }) { p in
            guard let t = files[p] else { throw NSError(domain: "x", code: 1) }
            return t
        }
        XCTAssertTrue(L.errors.isEmpty, L.errors.map { $0.msg }.joined(separator: "; "))
        XCTAssertEqual(L.txns.map { $0.payee.isEmpty ? $0.narration : $0.payee }.sorted(), ["a", "b", "c", "d"])
        XCTAssertTrue(globMatch("journals/*.bean", "journals/2026.bean"))
        XCTAssertFalse(globMatch("journals/*.bean", "journals/sub/2026.bean"))
        XCTAssertTrue(globMatch("**/*.bean", "a/b/c.bean"))
        XCTAssertTrue(globMatch("**/*.bean", "c.bean"))
        XCTAssertTrue(globMatch("j/202[56].bean", "j/2025.bean"))
        XCTAssertFalse(globMatch("j/202[!56].bean", "j/2025.bean"))
        // without a file list a wildcard can't be expanded: said so, not silently skipped
        let M = loadLedger(root: "main.bean") { p in files[p] ?? "" }
        XCTAssertTrue(M.errors.contains { $0.msg.contains("include") })
    }
}
