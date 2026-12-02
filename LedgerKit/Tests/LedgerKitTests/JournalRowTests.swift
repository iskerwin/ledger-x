import XCTest
@testable import LedgerKit

/// a journal line's figures, worked out once for the ledger: what it shows for each kind of entry, newest first
final class JournalRowTests: XCTestCase {
    private let L = loadLedger(root: "main.bean") { _ in """
    option "operating_currency" "CNY"
    2026-01-01 open Assets:Bank CNY
    2026-01-01 open Assets:Savings CNY
    2026-01-01 open Assets:Receivable:Personal CNY
    2026-01-01 open Liabilities:Card CNY
    2026-01-01 open Expenses:Food CNY,HKD
    2026-01-01 open Expenses:Fee:Bank CNY
    2026-01-01 open Income:Salary CNY

    2026-03-01 * "星巴克" "咖啡"
      Expenses:Food  38.00 CNY
      Liabilities:Card  -38.00 CNY

    2026-03-02 * "工资"
      Income:Salary  -18000.00 CNY
      Assets:Bank  18000.00 CNY

    2026-03-03 * "还款" #transfer
      Liabilities:Card  500.00 CNY
      Assets:Bank  -500.00 CNY

    2026-03-04 * "转账" "跨行" #transfer
      Expenses:Fee:Bank  2.00 CNY
      Assets:Bank  -102.00 CNY
      Assets:Savings  100.00 CNY

    2026-03-05 ! "港铁" #trip
      Expenses:Food  50.00 HKD @ 0.90 CNY
      Liabilities:Card  -45.00 CNY

    2026-03-06 * "聚餐"
      Expenses:Food  100.00 CNY
      Assets:Receivable:Personal  100.00 CNY
        person: "王五"
      Liabilities:Card  -200.00 CNY

    2026-03-07 balance Liabilities:Card  217.00 CNY
    2026-03-08 balance Assets:Bank  0.00 CNY
    2026-03-08 note Assets:Bank "换卡"
    """ }

    /// by the title on its line: the payee, else the narration
    private func row(_ payee: String, account: String? = nil) throws -> JournalRow {
        try XCTUnwrap(journalRows(L, account: account).first { $0.payee == payee })
    }

    func testNewestWrittenComesFirst() {
        XCTAssertEqual(journalRows(L).map(\.payee), ["聚餐", "港铁", "转账", "还款", "工资", "星巴克"])
    }

    func testSpendingShowsWhatWentOutAndTheNoteUnderThePayee() throws {
        let coffee = try row("星巴克")
        XCTAssertEqual(coffee.amounts, [ShownAmount(amount: -38, currency: "CNY", tone: .loss)])
        XCTAssertEqual(coffee.amounts.first?.text, "-¥38.00")
        XCTAssertEqual(coffee.note, "咖啡")
        XCTAssertEqual(coffee.kind, .expense)
        XCTAssertTrue(coffee.charged.isEmpty)
        XCTAssertFalse(coffee.marked)
        // one text on the header is the narration: it stands in for the payee, with nothing under it
        XCTAssertEqual(try row("工资").note, "")
        XCTAssertEqual(try row("工资").amounts, [ShownAmount(amount: 18000, currency: "CNY", tone: .gain)])
    }

    func testTransferShowsWhatMovedWithoutASign() throws {
        let paid = try row("还款")
        XCTAssertEqual(paid.amounts, [ShownAmount(amount: 500, currency: "CNY", tone: .neutral)])
        XCTAssertEqual(paid.amounts.first?.text, "¥500.00")
        XCTAssertEqual(paid.category, "转账")
        XCTAssertFalse(paid.marked)
    }

    func testTransferWithAFeeShowsWhatMovedAndTheFee() throws {
        let sent = try row("转账")
        XCTAssertEqual(sent.amounts, [ShownAmount(amount: 100, currency: "CNY", tone: .neutral), ShownAmount(amount: -2, currency: "CNY", tone: .loss)])
        XCTAssertTrue(sent.charged.isEmpty)
    }

    func testSpendingInAnotherCurrencyShowsWhatTheCardWasCharged() throws {
        let fare = try row("港铁")
        XCTAssertEqual(fare.amounts, [ShownAmount(amount: -50, currency: "HKD", tone: .loss)])
        XCTAssertEqual(fare.charged, [ShownAmount(amount: -45, currency: "CNY", tone: .neutral)])
        // 待确认 and a tag of its own
        XCTAssertTrue(fare.marked)
    }

    func testAccountsNameWhoThePersonalLinesAreWith() throws {
        XCTAssertTrue(try row("聚餐").accounts.hasSuffix(" · 王五"))
    }

    func testThroughAnAccountShowsWhatMovedInIt() throws {
        XCTAssertEqual(try row("星巴克", account: "Liabilities:Card").amounts, [ShownAmount(amount: -38, currency: "CNY", tone: .loss)])
        XCTAssertEqual(try row("还款", account: "Liabilities:Card").amounts, [ShownAmount(amount: 500, currency: "CNY", tone: .gain)])
        XCTAssertTrue(try row("港铁", account: "Liabilities:Card").charged.isEmpty)
        // only what moved money in it
        XCTAssertEqual(journalRows(L, account: "Liabilities:Card").map(\.payee), ["聚餐", "港铁", "还款", "星巴克"])
        // the parent account takes in its sub-accounts
        XCTAssertEqual(try row("聚餐", account: "Assets:Receivable").amounts, [ShownAmount(amount: 100, currency: "CNY", tone: .gain)])
    }

    func testDirectivesShowWhatTheySayLatestFirst() throws {
        let rows = journalDirectives(L)
        XCTAssertEqual(rows.map(\.directive), [.note, .balance, .balance])
        let note = rows[0]
        XCTAssertEqual(note.note, "换卡")
        XCTAssertEqual(note.category, "备注")
        XCTAssertTrue(note.amounts.isEmpty)
        // didn't hold: what it says, in red, and what the account held under it
        let wrong = rows[1]
        XCTAssertTrue(wrong.failed)
        XCTAssertEqual(wrong.amounts, [ShownAmount(amount: 0, currency: "CNY", tone: .loss)])
        XCTAssertEqual(wrong.charged, [ShownAmount(amount: 17398, currency: "CNY", tone: .neutral)])
        let held = rows[2]
        XCTAssertFalse(held.failed)
        XCTAssertEqual(held.amounts, [ShownAmount(amount: 217, currency: "CNY", tone: .neutral)])
        XCTAssertTrue(held.charged.isEmpty)
        // on an account, only its own
        XCTAssertEqual(journalDirectives(L, account: "Liabilities").map(\.date), ["2026-03-07"])
    }

    func testOnlyTransactionsWrittenInAFileCanBeChangedFromTheJournal() throws {
        XCTAssertTrue(try row("星巴克").entry.editable)
        XCTAssertFalse(journalDirectives(L)[0].entry.editable)
    }

    func testHiddenAmountsApplyWhenDrawnNotWhenWorkedOut() throws {
        let coffee = try row("星巴克")
        KitPrivacy.masked = true
        defer { KitPrivacy.masked = false }
        XCTAssertEqual(coffee.amounts.first?.text, "¥***")
    }

    /// an advance to be reimbursed and its refund read as the spending and the refund they are, in the bill's
    /// currency (what the account paid in another one underneath), not as money moving between accounts
    func testAdvanceAndItsRefundReadAsSpendingAndRefund() {
        let L = loadLedger(root: "main.bean") { _ in """
        option "operating_currency" "CNY"
        2026-01-01 open Assets:Bank:HK HKD
        2026-01-01 open Assets:EWallet CNY
        2026-01-01 open Assets:Receivable:Reimbursement CNY
        2026-01-01 open Assets:Receivable:Personal CNY

        2026-12-02 * "五金店" "工具" #reimbursed
          Assets:Receivable:Reimbursement  72.00 CNY @ 1.20055 HKD
          Assets:Bank:HK  -86.44 HKD

        2026-12-02 * "五金店" "工具退款" #reimbursed #refund
          Assets:EWallet  65.00 CNY
          Assets:Receivable:Reimbursement  -65.00 CNY

        2026-12-02 * "借给王五"
          Assets:Receivable:Personal  100.00 CNY
          Assets:EWallet  -100.00 CNY

        """ }
        let rows = journalRows(L)
        let advance = rows.first { $0.note == "工具" }!, refund = rows.first { $0.note == "工具退款" }!
        XCTAssertEqual(advance.amounts, [ShownAmount(amount: -72, currency: "CNY", tone: .loss)])
        XCTAssertEqual(advance.charged, [ShownAmount(amount: -86.44, currency: "HKD", tone: .neutral)])
        XCTAssertEqual(refund.amounts, [ShownAmount(amount: 65, currency: "CNY", tone: .gain)])
        XCTAssertEqual(refund.charged, [])
        // in the account it read as it moved there
        XCTAssertEqual(journalRows(L, account: "Assets:Bank:HK").first?.amounts, [ShownAmount(amount: -86.44, currency: "HKD", tone: .loss)])
        // lending to someone is still money moving
        let loan = rows.first { $0.payee == "借给王五" }!
        XCTAssertEqual(loan.amounts.first?.tone, .neutral)
        XCTAssertNil(reimbursementLines(loan.entry))
    }
}
