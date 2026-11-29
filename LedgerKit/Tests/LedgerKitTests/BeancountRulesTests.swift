import XCTest
@testable import LedgerKit

/// Rules where the app now does what Beancount 3.2 does (each one checked against bean-check by the adzuki parity run).
final class BeancountRulesTests: XCTestCase {
    func ledger(_ main: String, files: [String: String] = [:], listed: Bool = true) -> Ledger {
        let all = files.merging(["main.bean": main]) { a, _ in a }
        return loadLedger(root: "main.bean", listFiles: listed ? { Array(all.keys) } : nil) { path in
            guard let t = all[path] else { throw CocoaError(.fileNoSuchFile) }
            return t
        }
    }

    func hard(_ L: Ledger) -> [LedgerError] { L.errors.filter { !$0.soft } }

    // a reduction no lot matches: an error, and the transaction's postings in that currency are left out
    func testUnmatchedLotDropsItsPostings() {
        let L = ledger("""
        2020-01-01 open Assets:A
        2020-01-01 open Assets:S
        2020-01-02 * "buy"
          Assets:S   1 HOOL {10 USD}
          Assets:A  -10 USD
        2020-01-03 * "wrong lot"
          Assets:S  -1 HOOL {20 USD}
          Assets:A   20 USD
        """)
        XCTAssertEqual(hard(L).count, 1, L.errors.map(\.msg).joined(separator: "\n"))
        XCTAssertEqual(L.txns.last?.postings.count, 0)
        XCTAssertEqual(L.final["Assets:A"]?["USD"] ?? 0, -10, accuracy: 1e-9)
        XCTAssertEqual(L.final["Assets:S"]?["HOOL"] ?? 0, 1, accuracy: 1e-9)
    }

    // only the failed currency's postings go: the rest of the transaction stays
    func testOtherCurrencyKept() {
        let L = ledger("""
        2020-01-01 open Assets:A
        2020-01-01 open Assets:S
        2020-01-01 open Expenses:Fee
        2020-01-02 * "buy"
          Assets:S   1 HOOL {10 USD}
          Assets:A  -10 USD
        2020-01-03 * "wrong lot and a fee"
          Assets:S  -1 HOOL {20 USD}
          Assets:A   20 USD
          Expenses:Fee  5 CNY
          Assets:A  -5 CNY
        """)
        XCTAssertEqual(hard(L).count, 1, L.errors.map(\.msg).joined(separator: "\n"))
        XCTAssertEqual(L.txns.last?.postings.map(\.currency), ["CNY", "CNY"])
    }

    // Beancount has no AVERAGE reduction: an error, nothing booked
    func testAverageReductionIsAnError() {
        let L = ledger("""
        2020-01-01 open Assets:Avg "AVERAGE"
        2020-01-01 open Assets:Cash
        2020-01-02 * "buy"
          Assets:Avg   10 HOOL {100 USD}
          Assets:Avg   10 HOOL {120 USD}
          Assets:Cash
        2020-01-03 * "sell"
          Assets:Avg  -10 HOOL {} @ 130 USD
          Assets:Cash  1300 USD
        """)
        XCTAssertEqual(hard(L).count, 1, L.errors.map(\.msg).joined(separator: "\n"))
        XCTAssertTrue(hard(L)[0].msg.contains("AVERAGE"))
        XCTAssertEqual(L.inventory["Assets:Avg"]?.count, 2)
        XCTAssertEqual(L.final["Assets:Cash"]?["USD"] ?? 0, -2200, accuracy: 1e-9)
    }

    // the part after the root starts with an uppercase letter or a digit; the roots may be renamed
    func testAccountNames() {
        let L = ledger("""
        2020-01-01 open Assets:钱包
        2020-01-01 open Assets:Bank:微信
        2020-01-01 open Assets:2024
        2020-01-02 * "x"
          Assets:钱包  1 USD
          Assets:Bank:微信
        """)
        XCTAssertEqual(hard(L).map(\.line), [1, 5])
        XCTAssertTrue(hard(L).allSatisfy(\.accountMisuse))
        XCTAssertEqual(L.final["Assets:钱包"]?["USD"] ?? 0, 1, accuracy: 1e-9, "the entry is still read")

        let renamed = ledger("""
        option "name_assets" "Activa"
        2020-01-01 open Activa:Bank
        2020-01-01 open Assets:Bank
        """)
        XCTAssertEqual(hard(renamed).map(\.line), [3])
    }

    // two assertions of one account, currency and day must agree
    func testDuplicateBalances() {
        let L = ledger("""
        2020-01-01 open Assets:A
        2020-01-02 balance Assets:A  0.00 USD
        2020-01-02 balance Assets:A  0 USD
        2020-01-02 balance Assets:A  0.001 ~ 0.01 USD
        2020-01-02 balance Assets:A  0 CNY
        """)
        XCTAssertEqual(hard(L).map(\.line), [4], L.errors.map(\.msg).joined(separator: "\n"))
    }

    // a document whose file isn't in the repository; not judged before a save, as an attachment is written after it
    func testMissingDocument() {
        let main = """
        2020-01-01 open Assets:A
        2020-01-02 document Assets:A "docs/a.pdf"
        2020-01-03 document Assets:A "docs/b.pdf"
        """
        let L = ledger(main, files: ["docs/a.pdf": ""])
        XCTAssertEqual(hard(L).map(\.line), [3])
        XCTAssertTrue(hard(L)[0].missingFile)
        XCTAssertTrue(hard(ledger(main, listed: false)).isEmpty, "no list of the repository's files: nothing to compare")

        let before = ledger("2020-01-01 open Assets:A\n", files: ["docs/a.pdf": ""])
        XCTAssertTrue(reviewChange(before: before, after: L).isEmpty)
    }

    // leafonly: an account with only its open and balance assertions has nothing booked to it
    func testLeafOnlySkipsOpenAndBalance() {
        let L = ledger("""
        plugin "beancount.plugins.leafonly"
        2020-01-01 open Assets:Bank
        2020-01-01 open Assets:Bank:Main
        2020-01-01 open Assets:Cash
        2020-01-01 open Assets:Cash:Wallet
        2020-01-02 balance Assets:Bank  0 USD
        2020-01-02 note Assets:Cash "a note"
        """)
        let leaf = L.errors.filter { $0.msg.contains("leafonly") }
        XCTAssertEqual(leaf.map { $0.msg.hasPrefix("Assets:Cash ") }, [true], L.errors.map(\.msg).joined(separator: "\n"))
    }

    // not enough in the matching lots: an error, nothing of it booked
    func testNotEnoughToReduce() {
        let L = ledger("""
        option "booking_method" "FIFO"
        2020-01-01 open Assets:S
        2020-01-01 open Assets:Cash
        2020-01-02 * "buy"
          Assets:S   2 HOOL {10 USD}
          Assets:Cash
        2020-01-03 * "sell too many"
          Assets:S   -3 HOOL {}
          Assets:Cash  30 USD
        """)
        XCTAssertEqual(hard(L).map(\.line), [7], L.errors.map(\.msg).joined(separator: "\n"))
        XCTAssertEqual(L.txns.last?.postings.count, 0)
        XCTAssertEqual(L.final["Assets:S"]?["HOOL"] ?? 0, 2, accuracy: 1e-9)
    }

    // STRICT: several lots match and not all of them are taken — ambiguous; all of them taken is fine
    func testStrictAmbiguity() {
        let buys = """
        2020-01-01 open Assets:S "STRICT"
        2020-01-01 open Assets:Cash
        2020-01-02 * "buy"
          Assets:S   2 HOOL {10 USD}
          Assets:S   2 HOOL {12 USD}
          Assets:Cash

        """
        let some = ledger(buys + """
        2020-01-03 * "sell some"
          Assets:S   -3 HOOL {}
          Assets:Cash  33 USD
        """)
        XCTAssertEqual(hard(some).map(\.line), [7], some.errors.map(\.msg).joined(separator: "\n"))
        XCTAssertEqual(some.final["Assets:S"]?["HOOL"] ?? 0, 4, accuracy: 1e-9)

        let all = ledger(buys + """
        2020-01-03 * "sell all"
          Assets:S   -4 HOOL {}
          Assets:Cash  44 USD
        """)
        XCTAssertTrue(hard(all).isEmpty, all.errors.map(\.msg).joined(separator: "\n"))
        XCTAssertEqual(all.final["Assets:S"]?["HOOL"] ?? 0, 0, accuracy: 1e-9)
    }

    // forms don't offer AVERAGE, except to an account that has it; names are checked as Beancount does
    func testFormsFollowBeancount() {
        XCTAssertFalse(AccountForm.bookings.contains("AVERAGE"))
        XCTAssertEqual(AccountForm.bookings(keeping: "AVERAGE").last, "AVERAGE")
        XCTAssertEqual(AccountForm.bookings(keeping: "FIFO"), AccountForm.bookings)
        XCTAssertTrue(validNewAccount("Assets:Bank:微信"))
        XCTAssertFalse(validNewAccount("Assets:钱包"))
        XCTAssertFalse(validNewAccount("Assets:bank"))
        XCTAssertFalse(validNewAccount("Other:Bank"))
        guard case .failure = AccountForm(account: "Assets:钱包", date: "2020-01-01").directive(keeping: nil) else {
            return XCTFail("an account Beancount refuses can't be opened")
        }
    }

    // the check before a save finds a new error on a balance assertion; a failing assertion is still told once
    func testReviewSeesBalanceErrors() {
        let base = """
        2020-01-01 open Assets:A
        2020-01-02 balance Assets:A  0 USD

        """
        let before = ledger(base)
        let twice = reviewChange(before: before, after: ledger(base + "2020-01-02 balance Assets:A  0.001 ~ 0.01 USD\n"))
        XCTAssertEqual(twice.map(\.kind), [.error])
        let failing = reviewChange(before: before, after: ledger(base + "2020-01-03 balance Assets:A  5 USD\n"))
        XCTAssertEqual(failing.map(\.kind), [.balance])
    }
}
