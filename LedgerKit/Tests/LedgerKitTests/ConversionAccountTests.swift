import XCTest
@testable import LedgerKit

/// Picking another paying account (a transfer's receiving one) takes the conversion along only when the new account
/// holds that currency: a refund of an HKD-paid bill back to a CNY wallet is written in CNY, not in HKD.
final class ConversionAccountTests: XCTestCase {
    private let base = """
    option "operating_currency" "CNY"
    2026-01-01 open Assets:Bank:DemoHK HKD
    2026-01-01 open Assets:Bank:DemoHK2 HKD
    2026-01-01 open Assets:Wallet:Demo CNY
    2026-01-01 open Expenses:Shopping
    2026-01-01 open Equity:Opening
    2026-01-01 * "Opening"
      Assets:Bank:DemoHK   1000.00 HKD
      Assets:Bank:DemoHK2  1000.00 HKD
      Assets:Wallet:Demo   1000.00 CNY
      Equity:Opening      -2000.00 HKD
      Equity:Opening      -1000.00 CNY

    """

    private let purchase = """
    2026-10-20 * "Demo shop" "tools"
      Expenses:Shopping       72.00 CNY @ 1.20055 HKD
      Assets:Bank:DemoHK     -86.44 HKD

    """

    private func ledger(_ text: String) -> Ledger { loadLedger(root: "main.bean") { _ in text } }

    private func units(_ text: String, _ account: String, _ L: Ledger) -> (Double?, String?) {
        let p = validateText(text, L).txn?.postings.first { $0.account == account }
        return (p?.units, p?.currency)
    }

    func testARefundToAWalletInTheBillCurrencyDropsTheConversion() throws {
        let L = ledger(base + purchase), D = Derived(L)
        var d = refundDraft(try XCTUnwrap(L.txns.last), L, D, defaultFunding: nil)
        XCTAssertEqual(conversionCurrency(d, L, D), "HKD")
        d = settingConversionAccount(d, "Assets:Wallet:Demo", L, D)
        d.amount = "65"
        XCTAssertNil(draftIssue(d, L, D))
        let text = draftText(d, L, D)
        XCTAssertFalse(text.contains("HKD"), text)
        XCTAssertTrue(validateText(text, L).ok, text)
        let wallet = units(text, "Assets:Wallet:Demo", L)
        XCTAssertEqual(wallet.0, 65); XCTAssertEqual(wallet.1, "CNY")
        XCTAssertEqual(units(text, "Expenses:Shopping", L).0, -65)
    }

    func testAnotherAccountInTheSameCurrencyKeepsTheConversion() throws {
        let L = ledger(base + purchase), D = Derived(L)
        var d = refundDraft(try XCTUnwrap(L.txns.last), L, D, defaultFunding: nil)
        d = settingConversionAccount(d, "Assets:Bank:DemoHK2", L, D)
        XCTAssertEqual(d.rate, "1.20055")
        let text = draftText(d, L, D)
        XCTAssertTrue(validateText(text, L).ok, text)
        let bank = units(text, "Assets:Bank:DemoHK2", L)
        XCTAssertEqual(bank.0, 86.44); XCTAssertEqual(bank.1, "HKD")
    }

    func testATransferToAnAccountInTheSourceCurrencyDropsTheReceivedAmount() {
        let L = ledger(base), D = Derived(L)
        var d = newDraft(.transfer, D, defaultFunding: "Assets:Wallet:Demo")
        d.currency = "CNY"; d.amount = "100"
        d = settingConversionAccount(d, "Assets:Bank:DemoHK", L, D)
        d.toAmount = "108"
        XCTAssertEqual(conversionCurrency(d, L, D), "HKD")
        d = settingConversionAccount(d, "Assets:Wallet:Demo", L, D)
        XCTAssertEqual(d.to, "Assets:Wallet:Demo")
        XCTAssertEqual(d.toAmount, "")
    }
}
