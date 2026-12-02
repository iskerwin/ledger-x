import Foundation

// MARK: - Beancount plugins
//
// adzuki runs every plugin Beancount 3.2.3 ships, natively, in the order main.bean declares them, as bean-check does.
// A plugin of another name is Python, which the app cannot run: `unexecutedPlugins` names them.

public enum BuiltinPlugin: String, CaseIterable {
    case auto = "beancount.plugins.auto"
    case autoAccounts = "beancount.plugins.auto_accounts"
    case checkAverageCost = "beancount.plugins.check_average_cost"
    case checkClosing = "beancount.plugins.check_closing"
    case checkCommodity = "beancount.plugins.check_commodity"
    case checkDrained = "beancount.plugins.check_drained"
    case closeTree = "beancount.plugins.close_tree"
    case coherentCost = "beancount.plugins.coherent_cost"
    case commodityAttr = "beancount.plugins.commodity_attr"
    case currencyAccounts = "beancount.plugins.currency_accounts"
    case implicitPrices = "beancount.plugins.implicit_prices"
    case leafOnly = "beancount.plugins.leafonly"
    case noDuplicates = "beancount.plugins.noduplicates"
    case noUnused = "beancount.plugins.nounused"
    case oneCommodity = "beancount.plugins.onecommodity"
    case pedantic = "beancount.plugins.pedantic"
    case sellGains = "beancount.plugins.sellgains"
    case uniquePrices = "beancount.plugins.unique_prices"
}

/// something the app can put right for an error with one tap
public enum LedgerFix: Equatable {
    /// add `commodity <currency>` (check_commodity)
    case declareCommodity(String)
}

/// the plugins main.bean declares that the app does not run, each once, in the order declared
public func unexecutedPlugins(_ L: Ledger) -> [String] {
    var seen = Set<String>(), out: [String] = []
    for (name, _) in L.plugins {
        guard let n = name, BuiltinPlugin(rawValue: n) == nil, seen.insert(n).inserted else { continue }
        out.append(n)
    }
    return out
}

// MARK: where adzuki's plugin errors go (AdzukiErrors)

/// the first entry each currency turns up in, and the currencies in that order (Beancount reports them so)
func currencyFirstUses(_ L: Ledger) -> (first: [String: Entry], order: [String]) {
    var first: [String: Entry] = [:], order: [String] = []
    func seen(_ c: String?, _ e: Entry) {
        guard let c = c, !c.isEmpty, first[c] == nil else { return }
        first[c] = e; order.append(c)
    }
    for e in L.entries {
        switch e.type {
        case .open: for c in e.currencies { seen(c, e) }
        case .txn:
            for p in e.postings {
                seen(p.currency, e)
                if let c = p.cost?.currency { seen(c, e) }
                for b in p.booked ?? [] { seen(b.lot.cost?.currency, e) }
                seen(p.price?.currency, e)
            }
        case .balance: seen(e.currency, e)
        case .price: seen(e.currency, e); seen(e.quote, e)
        default: break
        }
    }
    // and the prices implicit_prices has added (made from the same postings, so nothing new in practice)
    for e in L.prices where e.synthetic { seen(e.currency, e); seen(e.quote, e) }
    return (first, order)
}

/// each directive noduplicates reports, with the one it repeats
func duplicates(_ L: Ledger) -> [(Entry, Entry)] {
    var out: [(Entry, Entry)] = []
    var last: [String: Entry] = [:]
    // in Beancount's order — by date, kind and line number, whatever the file — with the prices implicit_prices
    // made (duplicate prices are allowed, as in Beancount); the later of two is the one reported
    let all = (L.entries + L.prices.filter { $0.synthetic }).enumerated().sorted { a, b in
        let x = a.element, y = b.element
        if x.date != y.date { return x.date < y.date }
        let ox = typeOrder(x.type), oy = typeOrder(y.type)
        if ox != oy { return ox < oy }
        if x.line != y.line { return x.line < y.line }
        return a.offset < b.offset
    }.map { $0.element }
    for e in all {
        let k = entryKey(e)
        if let o = last[k], e.type != .price { out.append((e, o)) }
        last[k] = e
    }
    return out
}

/// a number as Beancount writes it out: as many decimals as it was written with
private func written(_ n: Double, _ digits: Int?) -> String {
    if let d = digits, d > 0 { return String(format: "%.\(d)f", n) }
    return numberKey(n)
}

private func numberKey(_ n: Double) -> String {
    let r = (n * 1e10).rounded() / 1e10
    return jsNumberString(r == 0 ? 0 : r)
}

/// what makes two directives the same for noduplicates: every field but the metadata (and the order of the
/// postings, tags, links, an open's currencies and a custom's values)
func entryKey(_ e: Entry) -> String {
    var f: [String] = [e.type.rawValue, e.date]
    switch e.type {
    case .txn:
        f += [e.flag, e.hasPayee ? e.payee : "\u{0}", e.narration, e.tags.sorted().joined(separator: ","), e.links.sorted().joined(separator: ",")]
        f += e.postings.map { p in
            var s = [p.flag ?? "", p.account, p.units.map { written($0, p.digits) } ?? "", p.currency ?? ""]
            if let c = p.cost {
                if let b = p.booked, !b.isEmpty {
                    s += b.map { x in [numberKey(x.take), x.lot.cost.map { [numberKey($0.number), $0.currency ?? "", $0.date ?? "", $0.label ?? ""].joined(separator: "/") } ?? ""].joined(separator: "@") }
                } else {
                    s += ["{", c.number.map(numberKey) ?? "", c.currency ?? "", c.date ?? "", c.label ?? ""]
                }
            }
            if let pr = p.price { s += ["@", pr.number.map(numberKey) ?? pr.raw.map(numberKey) ?? "", pr.currency ?? ""] }
            return s.joined(separator: "\u{1}")
        }.sorted()
    case .open: f += [e.account ?? "", e.currencies.sorted().joined(separator: ","), e.booking ?? ""]
    case .close: f += [e.account ?? ""]
    case .commodity: f += [e.currency ?? ""]
    case .balance: f += [e.account ?? "", written(e.number, e.digits), e.currency ?? "", e.tolerance.map(numberKey) ?? ""]
    case .pad: f += [e.account ?? "", e.source ?? ""]
    case .note: f += [e.account ?? "", e.comment ?? ""]
    case .document: f += [e.account ?? "", e.path ?? "", e.tags.sorted().joined(separator: ","), e.links.sorted().joined(separator: ",")]
    case .event: f += [e.name ?? "", e.eventDescription ?? ""]
    case .query: f += [e.name ?? "", e.query ?? ""]
    case .price: f += [e.currency ?? "", numberKey(e.number), e.quote ?? ""]
    case .custom: f += [e.name ?? ""] + e.values.map { $0.display }.sorted()
    }
    return f.joined(separator: "\u{2}")
}
