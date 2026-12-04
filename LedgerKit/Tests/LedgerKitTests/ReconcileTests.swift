import XCTest
@testable import LedgerKit

/// accounts with a statement / check day come up for a check the day after it
final class ReconcileTests: XCTestCase {
    private func ledger(_ text: String) -> Ledger { loadLedger(root: "main.bean") { _ in text } }

    private let base = """
    option "operating_currency" "CNY"
    2026-01-01 open Assets:Bank:BOC CNY
      statement_day: 10
    2026-01-01 open Assets:Cash
    2026-01-01 open Assets:Wallet CNY
    2026-01-01 open Liabilities:CreditCard:CMB CNY
      statement_day: 15
    2026-01-01 open Expenses:Food CNY
    2026-01-01 open Equity:Opening

    2026-01-02 * "Opening"
      Assets:Bank:BOC  500.00 CNY
      Assets:Cash  100 CNY
      Equity:Opening

    2026-10-09 * "Lunch"
      Expenses:Food  20.00 CNY
      Assets:Bank:BOC

    2026-10-10 * "Dinner"
      Expenses:Food  30.00 CNY
      Assets:Bank:BOC

    2026-10-11 * "Coffee"
      Expenses:Food  15.00 CNY
      Assets:Bank:BOC

    2026-10-12 * "Card"
      Expenses:Food  88.00 CNY
      Liabilities:CreditCard:CMB

    """

    func testDue() {
        let L = ledger(base)
        let due = reconcileDue(L, today: "2026-10-12")
        // only accounts with a day; the card's day (15th) last ended on 09-15, before any spending
        XCTAssertEqual(due.map { $0.account }, ["Assets:Bank:BOC", "Liabilities:CreditCard:CMB"])
        let boc = due[0]
        XCTAssertEqual(boc.day, "2026-10-10")
        XCTAssertEqual(boc.date, "2026-10-11")
        XCTAssertEqual(boc.ledger, 450)     // end of the 10th: the 10th's dinner is in, the 11th's coffee is after it
        XCTAssertEqual(boc.now, 435)        // what the bank app should show today
        XCTAssertEqual(boc.since, 1)
        XCTAssertEqual(boc.sinceTotal, -15)
        XCTAssertEqual(due[1].day, "2026-09-15")
        XCTAssertEqual(due[1].date, "2026-09-16")
        XCTAssertEqual(due[1].ledger, 0)
        XCTAssertEqual(due[1].now, -88)
        XCTAssertNil(boc.lastChecked)
    }

    func testDueTheDayAfter() {
        // the statement day's own entries still count towards it: it comes up once the day is over
        let onTheDay = reconcileDue(ledger(base), today: "2026-10-10").first { $0.account == "Assets:Bank:BOC" }
        XCTAssertEqual(onTheDay?.day, "2026-09-10")
        let after = reconcileDue(ledger(base), today: "2026-10-11").first { $0.account == "Assets:Bank:BOC" }
        XCTAssertEqual(after?.day, "2026-10-10")
        XCTAssertEqual(after?.date, "2026-10-11")
        XCTAssertEqual(after?.ledger, 450)
        // never in the future
        for t in ["2026-10-09", "2026-10-10", "2026-10-11", "2026-10-31", "2026-11-01"] {
            XCTAssertTrue(reconcileDue(ledger(base), today: t).allSatisfy { $0.date <= t }, t)
        }
    }

    func testStatementDayEntryMatchesCardBill() {
        // interest charged on the statement day is on that bill: the assertion holds it, as the card's bill does
        let L = ledger(base + "2026-10-15 * \"Interest\"\n  Expenses:Food  12.34 CNY\n  Liabilities:CreditCard:CMB\n")
        let due = reconcileDue(L, today: "2026-10-16").first { $0.account == "Liabilities:CreditCard:CMB" }
        XCTAssertEqual(due?.day, "2026-10-15")
        XCTAssertEqual(due?.date, "2026-10-16")
        XCTAssertEqual(due?.ledger, -100.34)
        let bill = cardCycles(L, today: "2026-10-16").first { $0.account == "Liabilities:CreditCard:CMB" }
        XCTAssertEqual(bill?.statement, due?.day)
        XCTAssertEqual(bill?.statementAmount ?? 0, -(due?.ledger ?? 0), accuracy: 0.001)
        let checked = ledger(base + "2026-10-15 * \"Interest\"\n  Expenses:Food  12.34 CNY\n  Liabilities:CreditCard:CMB\n"
                             + balanceLine(due!.date, due!.account, due!.ledger, due!.currency) + "\n")
        XCTAssertTrue(checked.balanceResults.allSatisfy { $0.ok })
    }

    func testNextCheckDays() {
        func next(_ today: String) -> String? { nextCheckDays(ledger(base), today: today).first { $0.account == "Assets:Bank:BOC" }?.day }
        XCTAssertEqual(next("2026-10-10"), "2026-10-11")
        XCTAssertEqual(next("2026-10-11"), "2026-10-11")
        XCTAssertEqual(next("2026-10-12"), "2026-11-11")
    }

    func testCheckedOnce() {
        // the check's assertion (or any later one) settles it until the next day comes round
        let checked = ledger(base + "2026-10-11 balance Assets:Bank:BOC 450.00 CNY\n")
        XCTAssertTrue(checked.balanceResults.allSatisfy { $0.ok })
        XCTAssertFalse(reconcileDue(checked, today: "2026-10-20").contains { $0.account == "Assets:Bank:BOC" })
        XCTAssertFalse(reconcileDue(checked, today: "2026-11-10").contains { $0.account == "Assets:Bank:BOC" })
        let next = reconcileDue(checked, today: "2026-11-11").first { $0.account == "Assets:Bank:BOC" }
        XCTAssertEqual(next?.day, "2026-11-10")
        XCTAssertEqual(next?.lastChecked, "2026-10-11")
        XCTAssertEqual(next?.ledger, 435)
        let line = balanceLine(next!.date, next!.account, next!.ledger, next!.currency)
        XCTAssertTrue(line.hasPrefix("2026-11-11 balance Assets:Bank:BOC"), line)
        XCTAssertTrue(line.hasSuffix("435.00 CNY"), line)
    }

    func testStatementDayAssertionNoLongerCovers() {
        // one written on the statement day itself, under the old rule, holds the day before's balance
        let old = ledger(base + "2026-10-10 balance Assets:Bank:BOC 480.00 CNY\n")
        XCTAssertEqual(reconcileDue(old, today: "2026-10-12").first { $0.account == "Assets:Bank:BOC" }?.day, "2026-10-10")
    }

    func testFutureEntriesLeftOut() {
        // something entered ahead of time isn't in the bank's balance yet
        let L = ledger(base + "2026-10-20 * \"Rent\"\n  Expenses:Food  100.00 CNY\n  Assets:Bank:BOC\n")
        XCTAssertEqual(reconcileDue(L, today: "2026-10-12").first?.now, 435)
    }

    func testOpenedAfterTheDay() {
        let L = ledger(base + "2026-10-10 open Assets:Bank:New CNY\n  statement_day: 10\n")
        XCTAssertFalse(reconcileDue(L, today: "2026-10-12").contains { $0.account == "Assets:Bank:New" })
    }
    func testBatchReconciliationMatchesIndependentBalances() {
        let L = ledger(base + """
        2026-10-11 * "Example transfer"
          Assets:Bank:BOC  12 CNY
          Assets:Bank:BOC  8 CNY
          Equity:Opening  -20 CNY
        """)
        for row in reconcileDue(L, today: "2026-10-12") {
            XCTAssertEqual(row.now, balance(L, account: row.account, currency: row.currency, endOf: "2026-10-12"))
            XCTAssertEqual(row.ledger, balance(L, account: row.account, currency: row.currency, endOf: row.day))
            let transactions = L.txns.filter { t in
                t.date > row.day && t.date <= "2026-10-12" && t.postings.contains { $0.account == row.account && $0.currency == row.currency }
            }
            XCTAssertEqual(row.since, transactions.count)
        }
    }

    func testInvalidTypedBalanceNeverBecomesAgreement() {
        XCTAssertTrue(reconciliationAgrees(input: "", expected: 100, confirmed: true))
        XCTAssertFalse(reconciliationAgrees(input: "100+", expected: 100, confirmed: true))
        XCTAssertFalse(reconciliationAgrees(input: "99", expected: 100, confirmed: true))
        XCTAssertTrue(reconciliationAgrees(input: "1,000.00", expected: 1000, confirmed: false))
        XCTAssertTrue(reconciliationAgrees(input: "-50", expected: -50, confirmed: false))
    }

}
