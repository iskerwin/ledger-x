import Foundation

// Links (^…) tie transactions together: a refund and its purchase, advances and the reimbursement
// that pays them back, the charges of one subscription. A link that lost its other half, or
// a group whose amounts do not add up, is usually a mistake worth pointing out.

public enum LinkRole: String {
    case refund, reimburse, float, subscription, document, other

    public static func of(_ link: String) -> LinkRole {
        // ^doc-…: ties a transaction to its attachments (`document` entries), written when one is uploaded
        if link.hasPrefix("doc-") { return .document }
        if link.hasPrefix("refund") { return .refund }
        if link.hasPrefix("reimburse") { return .reimburse }
        if isFloatLink(link) { return .float }
        if link.hasPrefix("sub-") { return .subscription }
        return .other
    }

    public var title: String {
        switch self {
        case .refund: return tr("退款", "Refund")
        case .reimburse: return tr("报销", "Reimbursement")
        case .float: return tr("备用金", "Petty cash")
        case .subscription: return tr("订阅", "Subscription")
        case .document: return tr("附件", "Attachment")
        case .other: return tr("自定义", "Custom")
        }
    }
}

public struct LinkIssue: Identifiable {
    public enum Kind: String {
        case refundAlone, refundNoPurchase, refundExceeds, refundAccount
        case reimburseNoAdvance, reimburseUnbalanced
        case subUnknown, subAccount
        case single
        case refundUnlinked, reimbursementUnlinked
    }
    public let kind: Kind
    /// nil for the "should have a link" issues
    public let link: String?
    public let txn: Entry
    public let detail: String

    public var id: String { kind.rawValue + "|" + (link ?? "") + "|" + txn.file + ":\(txn.line)|" + txn.date }
    /// a stable id that survives edits elsewhere in the file (used to ignore an issue)
    public var key: String { kind.rawValue + "|" + (link ?? "") + "|" + txn.date + "|" + txn.payee + "|" + txn.narration }

    public var isError: Bool {
        switch kind {
        case .refundAlone, .refundNoPurchase, .reimburseNoAdvance, .subUnknown: return true
        default: return false
        }
    }

    public var title: String {
        switch kind {
        case .refundAlone: return tr("退款链接只有这一笔", "Refund link is on this transaction only")
        case .refundNoPurchase: return tr("找不到退款对应的原交易", "The refunded purchase is missing")
        case .refundExceeds: return tr("退款金额大于原交易", "Refunds exceed the purchase")
        case .refundAccount: return tr("退款与原交易的科目不同", "Refund and purchase use different accounts")
        case .reimburseNoAdvance: return tr("报销回款找不到垫付", "Reimbursement has no advances")
        case .reimburseUnbalanced: return tr("报销回款与垫付不一致", "Reimbursement does not match the advances")
        case .subUnknown: return tr("订阅链接没有对应的订阅", "Subscription link has no subscription")
        case .subAccount: return tr("扣费科目与订阅不一致", "Charge account differs from the subscription")
        case .single: return tr("链接只出现在这一笔", "Link appears on this transaction only")
        case .refundUnlinked: return tr("退款未关联原交易", "Refund not linked to a purchase")
        case .reimbursementUnlinked: return tr("报销回款未关联垫付", "Reimbursement not linked to advances")
        }
    }
}

/// a figure shown under a link group (原价 / 已退 / 净支出 …), in the base currency
public struct LinkFigure: Identifiable {
    public var id: String { label }
    public let label: String
    public let value: Double
    public var currency: String = "CNY"
}

func expenseValue(_ t: Entry, _ L: Ledger) -> Double {
    var v = 0.0
    for p in t.postings where p.account.hasPrefix("Expenses:") {
        if let u = p.units, let c = p.currency { v += toCNY(L, u, c, t.date) ?? 0 }
    }
    return v
}

func receivableValues(_ t: Entry, _ L: Ledger) -> (plus: Double, minus: Double) {
    var plus = 0.0, minus = 0.0
    // the company's salary clearing account settles with its own ^salary-… links, even when a payout
    // nets it against a reimbursement in the same transaction
    for p in t.postings where p.account.hasPrefix("Assets:Receivable") && !isSalaryClearing(p.account) {
        guard let u = p.units, let c = p.currency else { continue }
        let v = toCNY(L, u, c, t.date) ?? 0
        // a refund of an advance makes it smaller: it is not money from the company
        if v > 0 || t.tags.contains("refund") { plus += v } else { minus -= v }
    }
    return (plus, minus)
}

/// a month's salary on the company account (^salary-…)
public func isSalaryLink(_ l: String) -> Bool { l.hasPrefix("salary-") }

/// petty cash (备用金, ^float-…): money the company hands over in advance on the reimbursement account, used up by
/// the advances that carry the same link and by what is handed back
public func isFloatLink(_ l: String) -> Bool { l.hasPrefix("float-") }

/// Assets:Receivable:Employer (公司往来): salary paid short or over, not a reimbursement advance
public func isSalaryClearing(_ a: String) -> Bool { a == "Assets:Receivable:Employer" || a.hasPrefix("Assets:Receivable:Employer:") }

/// money accounts (where it was paid from / back to), as opposed to what it was for
func isFunding(_ a: String) -> Bool {
    (a.hasPrefix("Assets:") && !a.hasPrefix("Assets:Receivable")) || a.hasPrefix("Liabilities:CreditCard")
}

/// A refund group split into what was paid and what came back. Refunds are the transactions tagged
/// #refund (or, untagged, those that reduce spending). What they are compared on is the "what for"
/// side — an expense, but also income returned (a salary advance), a loan repayment reversed or an
/// advance to be reimbursed — never the bank or card it went through.
struct RefundSplit {
    var purchases: [Entry] = []
    var refunds: [Entry] = []
    var paid = 0.0
    var back = 0.0
    /// what paid / back are in: the transactions' own currency when they share one, else the base
    /// currency at the first purchase's rate (so a rate that moved in between doesn't count as a difference)
    var currency = "CNY"
    var purchaseAccounts = Set<String>()
    func accounts(_ t: Entry) -> Set<String> { Set(t.postings.map { $0.account }.filter { !isFunding($0) }) }
}

func refundSplit(_ ts: [Entry], _ L: Ledger) -> RefundSplit {
    var r = RefundSplit()
    let tagged = ts.contains { $0.tags.contains("refund") }
    for t in ts {
        let isRefund = tagged ? t.tags.contains("refund") : expenseValue(t, L) < -0.005
        if isRefund { r.refunds.append(t) } else { r.purchases.append(t) }
    }
    for t in r.purchases { r.purchaseAccounts.formUnion(r.accounts(t)) }
    var ccys = Set<String>()
    for t in ts { for p in t.postings where !isFunding(p.account) { if let c = p.currency { ccys.insert(c) } } }
    let single = ccys.count == 1 ? ccys.first : nil
    let rateDate = (r.purchases.isEmpty ? ts : r.purchases).map { $0.date }.min() ?? ""
    r.currency = single ?? L.base
    func amount(_ t: Entry) -> Double {
        var v = 0.0
        for p in t.postings where !isFunding(p.account) {
            guard let u = p.units, let c = p.currency else { continue }
            v += single != nil ? u : (toCNY(L, u, c, rateDate) ?? 0)
        }
        return abs(v)
    }
    r.paid = r.purchases.reduce(0) { $0 + amount($1) }
    r.back = r.refunds.reduce(0) { $0 + amount($1) }
    return r
}

/// totals for one link's transactions
public func linkFigures(_ link: String, _ entries: [Entry], _ L: Ledger) -> [LinkFigure] {
    switch LinkRole.of(link) {
    case .refund:
        let r = refundSplit(entries, L)
        let paid = r.paid, back = r.back
        guard paid > 0 || back > 0 else { return [] }
        return [LinkFigure(label: tr("原价", "Paid"), value: roundTo(paid, 2), currency: r.currency),
                LinkFigure(label: tr("已退", "Refunded"), value: roundTo(back, 2), currency: r.currency),
                LinkFigure(label: tr("净支出", "Net"), value: roundTo(paid - back, 2), currency: r.currency)]
    case .reimburse:
        var plus = 0.0, minus = 0.0
        for t in entries { let r = receivableValues(t, L); plus += r.plus; minus += r.minus }
        guard plus > 0 || minus > 0 else { return [] }
        return [LinkFigure(label: tr("垫付", "Advanced"), value: roundTo(plus, 2)),
                LinkFigure(label: tr("已回款", "Paid back"), value: roundTo(minus, 2)),
                LinkFigure(label: tr("待回款", "Outstanding"), value: roundTo(plus - minus, 2))]
    case .float:
        var plus = 0.0, minus = 0.0
        for t in entries { let r = receivableValues(t, L); plus += r.plus; minus += r.minus }
        guard plus > 0 || minus > 0 else { return [] }
        return [LinkFigure(label: tr("领取", "Received"), value: roundTo(minus, 2)),
                LinkFigure(label: tr("已冲抵或退回", "Used or returned"), value: roundTo(plus, 2)),
                LinkFigure(label: tr("剩余", "Left"), value: roundTo(minus - plus, 2))]
    case .document:
        return []
    case .subscription, .other:
        let total = entries.reduce(0.0) { $0 + expenseValue($1, L) }
        return abs(total) > 0.005 ? [LinkFigure(label: tr("合计支出", "Total spent"), value: roundTo(total, 2))] : []
    }
}

/// every link problem in the ledger, errors first
public func linkIssues(_ L: Ledger, subscriptions subs: [Subscription]) -> [LinkIssue] {
    var byLink: [String: [Entry]] = [:]
    var order: [String] = []
    for t in L.txns where !t.synthetic {
        for l in t.links {
            if byLink[l] == nil { order.append(l) }
            if !(byLink[l]?.contains { $0 === t } ?? false) { byLink[l, default: []].append(t) }
        }
    }
    let subByLink = Dictionary(subs.map { ($0.link, $0) }, uniquingKeysWith: { a, _ in a })
    var out: [LinkIssue] = []

    for l in order {
        let ts = byLink[l] ?? []
        switch LinkRole.of(l) {
        case .refund:
            if ts.count == 1 { out.append(LinkIssue(kind: .refundAlone, link: l, txn: ts[0], detail: "^" + l)); continue }
            let r = refundSplit(ts, L)
            if r.purchases.isEmpty {
                for t in r.refunds { out.append(LinkIssue(kind: .refundNoPurchase, link: l, txn: t, detail: "^" + l)) }
                continue
            }
            if r.back > r.paid + 0.01, let last = r.refunds.last {
                out.append(LinkIssue(kind: .refundExceeds, link: l, txn: last,
                                     detail: String(format: tr("原价 %@，已退 %@", "Paid %@, refunded %@"), money(roundTo(r.paid, 2), r.currency), money(roundTo(r.back, 2), r.currency))))
            }
            for t in r.refunds {
                let accts = r.accounts(t)
                if !accts.isEmpty && !r.purchaseAccounts.isEmpty && accts.isDisjoint(with: r.purchaseAccounts) {
                    out.append(LinkIssue(kind: .refundAccount, link: l, txn: t,
                                         detail: accts.sorted().joined(separator: ", ") + " ≠ " + r.purchaseAccounts.sorted().joined(separator: ", ")))
                }
            }
        case .reimburse:
            var plus = 0.0, minus = 0.0
            var payout: Entry?
            for t in ts {
                let r = receivableValues(t, L)
                plus += r.plus; minus += r.minus
                if r.minus > 0 { payout = t }
            }
            if let p = payout {
                if plus < 0.005 {
                    out.append(LinkIssue(kind: .reimburseNoAdvance, link: l, txn: p, detail: "^" + l))
                } else if abs(plus - minus) > 0.01 {
                    out.append(LinkIssue(kind: .reimburseUnbalanced, link: l, txn: p,
                                         detail: String(format: tr("垫付 %@，回款 %@", "Advanced %@, paid back %@"), fmtNum(roundTo(plus, 2), 2), fmtNum(roundTo(minus, 2), 2))))
                }
            } else if ts.count == 1 && plus < 0.005 {
                out.append(LinkIssue(kind: .single, link: l, txn: ts[0], detail: "^" + l))
            }
        case .subscription:
            guard let s = subByLink[l] else {
                for t in ts { out.append(LinkIssue(kind: .subUnknown, link: l, txn: t, detail: "^" + l)) }
                continue
            }
            guard !s.account.isEmpty else { continue }
            for t in ts where !t.postings.contains(where: { $0.account == s.account }) {
                let accts = t.postings.filter { $0.account.hasPrefix("Expenses:") }.map { $0.account }
                guard !accts.isEmpty else { continue }
                out.append(LinkIssue(kind: .subAccount, link: l, txn: t, detail: accts.joined(separator: ", ") + " ≠ " + s.account))
            }
        case .float:
            // petty cash not used yet is one transaction; spending past it is the company owing you
            break
        case .document:
            // an attachment link is on its one transaction by design; its documents are not transactions
            break
        case .other:
            // a month's salary paid in full: one transaction is all there is
            if ts.count == 1 && !isSalaryLink(l) { out.append(LinkIssue(kind: .single, link: l, txn: ts[0], detail: "^" + l)) }
        }
    }

    for t in L.txns where !t.synthetic {
        if t.tags.contains("refund") && !t.links.contains(where: { $0.hasPrefix("refund") }) {
            out.append(LinkIssue(kind: .refundUnlinked, link: nil, txn: t, detail: "#refund"))
        }
        if t.tags.contains("reimbursement") && !t.links.contains(where: { $0.hasPrefix("reimburse") }) {
            out.append(LinkIssue(kind: .reimbursementUnlinked, link: nil, txn: t, detail: "#reimbursement"))
        }
    }
    return out.sorted { a, b in
        if a.isError != b.isError { return a.isError }
        return a.txn.date > b.txn.date
    }
}

/// the transaction's text with `link` added to (or, with `remove`, taken off) its header line
public func headerLinkEdit(_ src: String, link: String, remove: Bool) -> String {
    remove ? headerLinkReplace(src, link: link, with: nil) : headerWordAdd(src, "^" + link)
}

/// The words of a header line outside its strings (the flag, `#tag`, `^link`), and where a trailing comment starts
/// (the line's length when there is none). A `"` escaped inside a string is part of it, not its end.
func headerWords(_ c: [Character]) -> (words: [Range<Int>], comment: Int) {
    let blank: (Character) -> Bool = { $0 == " " || $0 == "\t" }
    var words: [Range<Int>] = []
    var k = 0
    while k < c.count, c[k] != ";" {
        if blank(c[k]) { k += 1; continue }
        if c[k] == "\"" {
            k += 1
            while k < c.count, c[k] != "\"" { k += c[k] == "\\" ? 2 : 1 }
            k += 1
            continue
        }
        let start = k
        while k < c.count, !blank(c[k]), c[k] != "\"" { k += 1 }
        words.append(start..<k)
    }
    return (words, min(k, c.count))
}

/// The transaction's text with `word` (`#tag` or `^link`) added to its header line, before a trailing comment.
/// Unchanged when the header already has that word (the same text inside the payee, narration or comment
/// does not count).
public func headerWordAdd(_ src: String, _ word: String) -> String {
    var lines = src.components(separatedBy: "\n")
    guard let i = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return src }
    let c = Array(lines[i])
    let (words, comment) = headerWords(c)
    if words.contains(where: { String(c[$0]) == word }) { return src }
    var head = String(c[..<comment])
    while head.last == " " || head.last == "\t" { head.removeLast() }
    let rest = String(c[comment...])
    lines[i] = head + " " + word + (rest.isEmpty ? "" : " " + rest)
    return lines.joined(separator: "\n")
}

/// A refund and the purchase it refunds share a link (^refund-…): the ops that rename or remove it on the other of the pair,
/// when this transaction (`oldText`) is edited into `newText` or deleted (`newText` nil).
public func pairedLinkOps(_ L: Ledger, oldText: String, newText: String?) -> [Op] {
    let oldLinks = Set(linksOnHeader(oldText)), newLinks = Set(newText.map(linksOnHeader) ?? [])
    let removed = oldLinks.subtracting(newLinks).filter { $0.hasPrefix("refund") }
    guard !removed.isEmpty else { return [] }
    let added = Array(newLinks.subtracting(oldLinks).filter { $0.hasPrefix("refund") })
    let me = oldText.trimmingCharacters(in: .whitespacesAndNewlines)
    var ops: [Op] = []
    for l in removed.sorted() {
        // only a pair: with several refunds sharing the link, the others still need it
        let others = L.txns.filter { $0.links.contains(l) && !$0.synthetic && $0.src.trimmingCharacters(in: .whitespacesAndNewlines) != me }
        guard others.count == 1, let p = others.first else { continue }
        var op = entryOp(p, text: headerLinkReplace(p.src, link: l, with: added.count == 1 ? added[0] : nil))
        op.silent = true
        ops.append(op)
    }
    return ops
}

/// the transaction's text with `^link` on its header line changed to `^new`, or taken off (`new` nil). Only a link
/// word counts: the same text inside the payee or narration, or in a trailing comment, stays as written
public func headerLinkReplace(_ src: String, link: String, with new: String?) -> String {
    var lines = src.components(separatedBy: "\n")
    guard let i = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return src }
    var c = Array(lines[i])
    let blank: (Character) -> Bool = { $0 == " " || $0 == "\t" }
    for r in headerWords(c).words.reversed() where String(c[r]) == "^" + link {
        if let new = new {
            c.replaceSubrange(r, with: Array("^" + new))
        } else {
            var from = r.lowerBound
            while from > 0, blank(c[from - 1]) { from -= 1 }
            c.removeSubrange(from..<r.upperBound)
        }
    }
    lines[i] = String(c)
    return lines.joined(separator: "\n")
}
