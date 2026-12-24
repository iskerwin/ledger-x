import Foundation

// MARK: - weights, interpolation, booking

public struct Weight { public let n: Double; public let c: String }

public func weight(_ p: Posting) -> Weight? {
    guard let units = p.units, let currency = p.currency else { return nil }
    if let cost = p.cost, let num = cost.number, let cc = cost.currency { return Weight(n: units * num, c: cc) }
    if let pr = p.price, let pc = pr.currency, pr.number != nil || (pr.total && pr.raw != nil) {
        if pr.total { return Weight(n: sign(units) * abs(pr.raw!), c: pc) }
        return Weight(n: units * pr.number!, c: pc)
    }
    return Weight(n: units, c: currency)
}

/// the same weight on the decimal numbers as written (for amounts that are filled in and shown)
func decimalWeight(_ p: Posting) -> (n: Decimal, c: String)? {
    guard let units = p.units, let currency = p.currency else { return nil }
    if let cost = p.cost, let num = cost.number, let cc = cost.currency { return (decimalOf(units) * decimalOf(num), cc) }
    if let pr = p.price, let pc = pr.currency, pr.number != nil || (pr.total && pr.raw != nil) {
        if pr.total { return ((units < 0 ? -1 : 1) * decimalOf(abs(pr.raw!)), pc) }
        return (decimalOf(units) * decimalOf(pr.number!), pc)
    }
    return (decimalOf(units), currency)
}

/// What a posting breaks of its account's open line: used before the account opened, after it closed, or in a
/// currency the open line leaves out. The same check for the whole ledger and for a form before it is saved.
func accountUseErrors(_ t: Entry, _ p: Posting, _ acc: Account) -> [LedgerError] {
    var out: [LedgerError] = []
    func add(_ msg: String) { var e = LedgerError(entry: t, msg: msg); e.accountMisuse = true; out.append(e) }
    if let o = acc.open, t.date < o { add(Said.notOpenUntil(p.account, o)) }
    else if let c = acc.close, t.date > c { add(Said.closed(p.account, c)) }
    if !acc.currencies.isEmpty, let c = p.currency, !acc.currencies.contains(c) { add(Said.notAllowed(p.account, c)) }
    return out
}

/// How far a transaction may be off balance in each currency, as Beancount works it out: only numbers written
/// with decimals count (half the last digit, `inferred_tolerance_multiplier`); whole numbers set nothing. A
/// currency's own `inferred_tolerance_default` ("CNY:0.01") counts as well when the transaction uses it, the larger
/// one wins; a currency with nothing to go by uses "*:0.005" if set, else it must balance exactly.
struct BalanceTolerance {
    var multiplier: Decimal = 0.5
    var defaults: [String: Decimal] = [:]

    init(options: [String: [String?]]) {
        let posix = Locale(identifier: "en_US_POSIX")
        if let m = (options["inferred_tolerance_multiplier"]?.first ?? nil).flatMap({ Decimal(string: $0, locale: posix) }) { multiplier = m }
        for raw in options["inferred_tolerance_default"] ?? [] {
            let parts = (raw ?? "").split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, let v = Decimal(string: parts[1], locale: posix) { defaults[parts[0]] = v }
        }
    }

    func of(_ t: Entry) -> [String: Decimal] {
        var tol: [String: Decimal] = [:]
        for p in t.postings {
            for c in [p.units != nil ? p.currency : nil, p.cost?.currency, p.price?.currency].compactMap({ $0 }) {
                if let v = defaults[c] { tol[c] = v }
            }
        }
        for p in t.postings {
            guard p.units != nil, let d = p.digits, d > 0, !p.interpolated, let c = p.currency else { continue }
            tol[c] = max(tol[c] ?? 0, multiplier * Decimal(sign: .plus, exponent: -d, significand: 1))
        }
        return tol
    }

    func of(_ t: Entry, _ c: String) -> Decimal { of(t)[c] ?? defaults["*"] ?? 0 }

    /// the residuals beyond what is allowed, per currency
    func unbalanced(_ t: Entry) -> [(String, Double)] {
        weightSums(t).filter { c, v in abs(v) > doubleOf(of(t, c)) + 1e-9 }
    }

    /// The decimal places Beancount rounds an amount it fills in to: those of twice the tolerance (0.005 → 0.01),
    /// half to even. Nil when there is no tolerance, or it isn't a short number like one a person would write: the
    /// amount is then filled in exactly (0.002 AAPL at 343.6395 USD leaves 0.687279 USD, not 0.69).
    func fillPlaces(_ t: Entry, _ c: String) -> Int? {
        let tol = of(t, c)
        guard tol > 0 else { return nil }
        let q = significantDigits(2 * tol)
        return q.digits < 5 ? q.places : nil
    }
}

/// `x` without its trailing zeros: how many significant digits it has and the decimal places it goes to
/// (0.010 → 1 digit, 2 places; 20 → 1 digit, -1 places)
func significantDigits(_ x: Decimal) -> (digits: Int, places: Int) {
    let parts = x.magnitude.description.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    var whole = parts[0], frac = parts.count > 1 ? parts[1] : ""
    while frac.hasSuffix("0") { frac.removeLast() }
    var places = frac.count
    if frac.isEmpty { while whole.count > 1 && whole.hasSuffix("0") { whole.removeLast(); places -= 1 } }
    return (max((whole + frac).drop { $0 == "0" }.count, 1), places)
}

/// sums of weights per currency, in first-seen order
func weightSums(_ t: Entry) -> [(String, Double)] {
    var order: [String] = []
    var sums: [String: Double] = [:]
    for p in t.postings {
        guard let w = weight(p) else { continue }
        if sums[w.c] == nil { order.append(w.c) }
        sums[w.c, default: 0] += w.n
    }
    return order.map { ($0, sums[$0]!) }
}

// fill one unknown per weight currency: missing units, price number or cost number
/// the amounts a draft leaves out, for `checkText` (a ledger is read by adzuki)
func interpolate(_ t: Entry, _ tolerance: BalanceTolerance, _ errors: inout [LedgerError]) {
    enum What { case units, cost, price }
    var unknown: [(p: Posting, what: What)] = []
    for p in t.postings {
        if p.units == nil { unknown.append((p, .units)) }
        else if let c = p.cost, c.number == nil, p.booked == nil, c.currency != nil { unknown.append((p, .cost)) }
        else if let pr = p.price, pr.raw == nil, pr.currency != nil { unknown.append((p, .price)) }
    }
    if unknown.isEmpty { return }
    var resOrder: [String] = []
    var res: [String: Double] = [:]
    // the residual again on the decimal numbers: a filled-in amount is rounded from it as Beancount does
    // (10.00 - 2.675 leaves 7.325, filled in as 7.32), or kept exact when there is nothing to round to
    var resD: [String: Decimal] = [:]
    for p in t.postings {
        guard let w = weight(p) else { continue }
        if res[w.c] == nil { resOrder.append(w.c) }
        res[w.c, default: 0] += w.n
        if let wd = decimalWeight(p) { resD[wd.c, default: 0] += wd.n }
    }
    func filled(_ c: String) -> (units: Double, digits: Int) {
        let x = -(resD[c] ?? decimalOf(res[c] ?? 0))
        // rounded, it keeps the places it was rounded to (-35.00, which noduplicates tells from -35)
        if let n = tolerance.fillPlaces(t, c) { return (doubleOf(rounded(x, n, .halfEven)), max(n, 0)) }
        return (doubleOf(x), max(significantDigits(x).places, 0))
    }
    let spread = unknown.filter { $0.what == .units && $0.p.currency == nil }
    let fixed = unknown.filter { !($0.what == .units && $0.p.currency == nil) }
    for u in fixed {
        let p = u.p
        let c: String
        switch u.what {
        case .units: c = p.cost?.currency ?? p.price?.currency ?? p.currency ?? ""
        case .cost: c = p.cost!.currency!
        case .price: c = p.price!.currency!
        }
        let r = res[c] ?? 0
        switch u.what {
        case .units:
            if p.cost != nil || p.price != nil { errors.append(LedgerError(entry: t, msg: tr("缺数量的分录不能带成本或价格", "A posting without units cannot have a cost or price"))); continue }
            (p.units, p.digits) = filled(c); p.interpolated = true
        case .cost, .price:
            // the residual over the units, in decimal as Beancount divides (1.001 / 11 is 0.091, not 0.0909999…);
            // zero units leave nothing to divide by
            guard let units = p.units, units != 0 else {
                errors.append(LedgerError(entry: t, msg: tr("数量为 0，无法推算单价或成本", "Zero units: the price or cost cannot be worked out")))
                continue
            }
            let total = abs(resD[c] ?? decimalOf(r))
            let per = doubleOf(total / abs(decimalOf(units)))
            if u.what == .cost {
                p.cost!.number = per; p.cost!.interpolated = true
            } else {
                p.price!.number = per
                p.price!.raw = p.price!.total ? doubleOf(total) : per
                p.price!.interpolated = true
            }
        }
        if res[c] == nil { resOrder.append(c) }
        res[c] = 0
        resD[c] = 0
    }
    if spread.count > 1 { errors.append(LedgerError(entry: t, msg: tr("只能有一条分录省略金额", "Only one posting may omit its amount"))) }
    if let m = spread.first?.p, let idx = t.postings.firstIndex(where: { $0 === m }) {
        let ccys = resOrder.filter { abs(res[$0] ?? 0) > EPS }
        let fill: [Posting] = ccys.map { c in
            let x = m.shallowCopy()
            (x.units, x.digits) = filled(c)
            x.currency = c
            x.interpolated = true
            return x
        }
        t.postings.replaceSubrange(idx...idx, with: fill)
    }
}

func matchLot(_ lot: Lot, _ spec: CostSpec) -> Bool {
    guard let lc = lot.cost else { return false }
    if let c = spec.currency, lc.currency != c { return false }
    if let pu = spec.perUnit, abs(lc.number - pu) > 1e-7 { return false }
    if let d = spec.date, lc.date != d { return false }
    if let l = spec.label, lc.label != l { return false }
    return true
}

/// a draft's postings against the lots it would take from, for `checkText` (a ledger is booked by adzuki)
func bookTxn(_ t: Entry, _ inv: inout [String: [Lot]], _ methodOf: (String) -> String, _ errors: inout [LedgerError]) {
    for p in t.postings {
        guard let spec = p.cost, let units = p.units, let currency = p.currency else { continue }
        let lots = inv[p.account] ?? []
        if inv[p.account] == nil { inv[p.account] = [] }
        let same = lots.filter { $0.currency == currency && $0.cost != nil }
        let reducing = same.contains { sign($0.units) == -sign(units) }
        let method = methodOf(p.account)
        if !reducing || method == "NONE" {
            // augmentation: resolve per-unit cost now (may still be missing → interpolation)
            if spec.perUnit != nil || spec.total != nil {
                spec.number = (spec.perUnit ?? 0) + (spec.total != nil ? spec.total! / abs(units) : 0)
            }
            spec.date = spec.date ?? t.date
            p.augment = true
            continue
        }
        // reduction
        var cands = same.filter { sign($0.units) == -sign(units) && matchLot($0, spec) }
        if cands.isEmpty {
            errors.append(LedgerError(entry: t, msg: Said.noLot(p.account, currency, spec.raw), soft: true))
            continue
        }
        var need = abs(units)
        let avail = cands.reduce(0.0) { $0 + abs($1.units) }
        if avail + 1e-9 < need {
            errors.append(LedgerError(entry: t, msg: tr("\(p.account) 的 \(currency) 不够减：需要 \(fmtNum(need, 4))，只有 \(fmtNum(avail, 4))", "\(p.account): not enough \(currency) to reduce: need \(fmtNum(need, 4)), have \(fmtNum(avail, 4))"), soft: true))
        }
        if method == "STRICT" && cands.count > 1 && abs(avail - need) > 1e-9 {
            let costs = Set(cands.map { "\($0.cost!.number)|\($0.cost!.date ?? "")|\($0.cost!.label ?? "")" })
            if costs.count > 1 {
                errors.append(LedgerError(entry: t, msg: tr("\(p.account) 有多个 \(currency) 批次符合 {\(spec.raw)}，STRICT 无法确定，已按 FIFO 处理", "\(p.account): several \(currency) lots match {\(spec.raw)}; ambiguous under STRICT, booked as FIFO"), soft: true))
            }
        }
        if method == "LIFO" { cands.reverse() }
        else if method == "HIFO" {
            // stable sort, highest cost first
            cands = cands.enumerated().sorted { a, b in
                a.element.cost!.number != b.element.cost!.number ? a.element.cost!.number > b.element.cost!.number : a.offset < b.offset
            }.map { $0.element }
        }
        // AVERAGE: cost basis is the average of all matching lots; units come off oldest first
        var avg: Double? = nil
        if method == "AVERAGE" {
            let tot = cands.reduce(0.0) { $0 + abs($1.units) * $1.cost!.number }
            avg = tot / avail
        }
        var costSum = 0.0
        var booked: [Booked] = []
        for l in cands {
            if need <= 1e-12 { break }
            let take = min(need, abs(l.units))
            costSum += take * l.cost!.number
            need -= take
            booked.append(Booked(lot: l, take: take))
        }
        let took = abs(units) - need
        spec.number = avg ?? (took != 0 ? costSum / took : 0)
        if spec.currency == nil { spec.currency = cands[0].cost!.currency }
        p.booked = booked
    }
}

func applyInventory(_ t: Entry, _ inv: inout [String: [Lot]]) {
    for p in t.postings {
        guard let units = p.units, let currency = p.currency else { continue }
        var lots = inv[p.account] ?? []
        if let booked = p.booked {
            for b in booked { b.lot.units += sign(units) * b.take }
            lots.removeAll { abs($0.units) < 1e-9 }
            inv[p.account] = lots
            continue
        }
        if let c = p.cost, p.augment {
            let label = c.label
            if let hit = lots.first(where: { $0.currency == currency && $0.cost != nil && $0.cost!.number == c.number && $0.cost!.currency == c.currency && $0.cost!.date == c.date && $0.cost!.label == label }) {
                hit.units += units
            } else {
                lots.append(Lot(units: units, currency: currency, cost: LotCost(number: c.number ?? 0, currency: c.currency, date: c.date, label: label)))
            }
            inv[p.account] = lots
            continue
        }
        if let hit = lots.first(where: { $0.currency == currency && $0.cost == nil }) { hit.units += units }
        else { lots.append(Lot(units: units, currency: currency, cost: nil)) }
        inv[p.account] = lots
    }
}

// MARK: - loading

/// the ledger-x.json of a folder on this computer
public func ledgerConfig(folder: URL) -> LedgerXConfig? {
    (try? String(contentsOf: folder.appendingPathComponent(LedgerXConfig.path), encoding: .utf8)).flatMap(LedgerXConfig.parse)
}

/// the ledger in a folder on this computer, starting from ledger-x.json's main file, else main.bean; nil without that file.
/// Parsed again only when the folder no longer holds what the last reading of it went by (`FolderLedgers`).
public func loadLedger(folder: URL) -> Ledger? {
    let root = folderMain(folder)
    guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(root).path) else { return nil }
    if let kept = FolderLedgers.current(folder) { return kept }
    let load = readFolderLedger(root: root, folder: folder)
    FolderLedgers.keep(load, for: folder)
    return load.ledger
}

func folderMain(_ folder: URL) -> String {
    let written = ledgerConfig(folder: folder)?.main?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return written.isEmpty ? "main.bean" : written
}

func folderFiles(_ folder: URL) -> [String] {
    ((try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".git/") }
}

/// readFile(path) returns the text of a repo file (paths relative to the repo root); `listFiles` gives every file in
/// the repository, for includes with wildcards (`include "journals/*.bean"`) and documents folders. adzuki reads, books
/// and checks it as Beancount does (`loadLedgerAdzuki`).
public func loadLedger(root: String = "main.bean", listFiles: (() -> [String])? = nil, readFile: @escaping (String) throws -> String) -> Ledger {
    loadLedgerAdzuki(root: root, listFiles: listFiles, readFile: readFile)
}

/// a shell wildcard against a repo path: `*` and `?` stay within one folder, `**` crosses folders, `[abc]` a set
public func globMatch(_ pattern: String, _ path: String) -> Bool {
    var re = "^"
    let cs = Array(pattern)
    var i = 0
    while i < cs.count {
        let c = cs[i]
        if c == "*" {
            if i + 1 < cs.count && cs[i + 1] == "*" {
                // "**/" also matches no folder at all
                if i + 2 < cs.count && cs[i + 2] == "/" { re += "(?:.*/)?"; i += 3; continue }
                re += ".*"; i += 2; continue
            }
            re += "[^/]*"
        } else if c == "?" {
            re += "[^/]"
        } else if c == "[" , let end = cs[i...].firstIndex(of: "]") {
            var set = String(cs[(i + 1)..<end]).replacingOccurrences(of: "\\", with: "\\\\")
            if set.hasPrefix("!") { set = "^" + set.dropFirst() }
            re += "[" + set + "]"
            i = end + 1
            continue
        } else {
            re += NSRegularExpression.escapedPattern(for: String(c))
        }
        i += 1
    }
    re += "$"
    return path.range(of: re, options: .regularExpression) != nil
}

public func normalizePath(_ p: String) -> String {
    var parts: [String] = []
    for s in p.split(separator: "/", omittingEmptySubsequences: false) {
        if s == ".." { if !parts.isEmpty { parts.removeLast() } }
        else if !s.isEmpty && s != "." { parts.append(String(s)) }
    }
    return parts.joined(separator: "/")
}

func typeOrder(_ t: EntryType) -> Int {
    switch t {
    case .open: return -2
    case .balance: return -1
    case .document: return 1
    case .close: return 2
    default: return 0
    }
}

// MARK: - currency conversion

func buildRates(_ L: Ledger) {
    struct Pair { let date: String; let base: String; let quote: String; let rate: Double }
    var pairs: [Pair] = []
    // (the prices implicit_prices adds come from the postings below)
    // a negative price is an error, never a rate
    for p in L.prices where !p.synthetic && p.number > 0 { pairs.append(Pair(date: p.date, base: p.currency ?? "", quote: p.quote ?? "", rate: p.number)) }
    for t in L.txns {
        for p in t.postings {
            // a per-unit price, or a total one (@@) over the units
            if let pr = p.price, let c = p.currency, let pc = pr.currency, c != pc,
               (pr.number ?? pr.raw ?? 0) >= 0,
               let n = pr.number ?? (pr.total ? pr.raw.flatMap { r in p.units.flatMap { u in u != 0 ? abs(r) / abs(u) : nil } } : nil), n != 0 {
                pairs.append(Pair(date: t.date, base: c, quote: pc, rate: n))
            }
            if let cost = p.cost, let n = cost.number, n != 0, let c = p.currency, let cc = cost.currency, c != cc {
                pairs.append(Pair(date: t.date, base: c, quote: cc, rate: n))
            }
        }
    }
    pairs = pairs.enumerated().sorted { a, b in a.element.date != b.element.date ? a.element.date < b.element.date : a.offset < b.offset }.map { $0.element }
    // currencies by number, the base first; each pair of them (lower name first) with the latest rate between them,
    // in the order first seen: solving goes through them in that order
    let base = L.base
    var number: [String: Int] = [base: 0], names = [base]
    func numbered(_ c: String) -> Int {
        if let n = number[c] { return n }
        number[c] = names.count; names.append(c)
        return names.count - 1
    }
    var keys: [(a: Int, b: Int)] = [], latest: [Double] = []
    var at: [Int: Int] = [:]   // a pair (a × count + b, counted as currencies are numbered) → its place in keys
    var series: [String: [RatePoint]] = [:]
    // each currency's value in the base, through the latest rates, and the order they were reached in
    func solve() -> [(String, Double)] {
        var v = [Double?](repeating: nil, count: names.count)
        v[0] = 1
        var order = [0]
        var changed = true
        while changed {
            changed = false
            for (k, (a, b)) in keys.enumerated() {
                if let vb = v[b], v[a] == nil { v[a] = latest[k] * vb; order.append(a); changed = true }
                else if let va = v[a], v[b] == nil { v[b] = va / latest[k]; order.append(b); changed = true }
            }
        }
        return order.map { (names[$0], v[$0]!) }
    }
    var i = 0
    while i < pairs.count {
        let d = pairs[i].date
        while i < pairs.count && pairs[i].date == d {
            let p = pairs[i]; i += 1
            if p.rate != 0 {
                // one rate per pair of currencies, whichever way it was written: the latest wins
                // (CNY @ 1.09 HKD after a price HKD 0.926 CNY means 1 HKD = 0.914 CNY from then on, as in Beancount)
                let (a, b, r) = p.base < p.quote ? (p.base, p.quote, p.rate) : (p.quote, p.base, 1 / p.rate)
                let x = numbered(a), y = numbered(b)
                let pair = x << 32 | y
                if let k = at[pair] { latest[k] = r } else { at[pair] = keys.count; keys.append((x, y)); latest.append(r) }
            }
        }
        for (c, x) in solve() { series[c, default: []].append(RatePoint(date: d, v: x)) }
    }
    L.rates = series
}

public func toCNY(_ L: Ledger, _ n: Double, _ c: String, _ date: String? = nil) -> Double? {
    if c == L.base { return n }
    guard let s = L.rates[c], !s.isEmpty else { return nil }
    var lo = 0, hi = s.count - 1, best = 0
    if let date = date {
        while lo <= hi {
            let m = (lo + hi) >> 1
            if s[m].date <= date { best = m; lo = m + 1 } else { hi = m - 1 }
        }
    } else { best = hi }
    return n * s[best].v
}

// MARK: - helpers

public func fmtNum(_ n: Double?, _ d: Int = 2) -> String {
    guard let n = n, !n.isNaN else { return "" }
    let s = toFixed(abs(n), d)
    let parts = s.split(separator: ".", omittingEmptySubsequences: false)
    let ip = String(parts[0])
    var grouped = ""
    for (k, ch) in ip.enumerated() {
        if k > 0 && (ip.count - k) % 3 == 0 { grouped.append(",") }
        grouped.append(ch)
    }
    return (n < -EPS ? "-" : "") + grouped + (parts.count > 1 ? "." + parts[1] : "")
}

public func balancesAt(_ L: Ledger, _ date: String?) -> [String: [String: Double]] {
    var bal: [String: [String: Double]] = [:]
    for t in L.txns {
        if let d = date, t.date > d { break }
        for p in t.postings { if let u = p.units, let c = p.currency { bal[p.account, default: [:]][c, default: 0] += u } }
    }
    return bal
}

// MARK: - checking text before it is written

public struct CheckResult {
    public var ok: Bool
    public var errors: [LedgerError]
    public var warnings: [LedgerError]
    public var entries: [Entry]
    public var msg: String?
}

public func checkText(_ text: String, _ L: Ledger?) -> CheckResult {
    let r = parseFile(text, file: "draft")
    var errors = r.errors
    if !r.includes.isEmpty || !r.options.isEmpty || !r.plugins.isEmpty { errors.append(LedgerError(file: nil, line: nil, msg: tr("include / option / plugin 请直接改 main.bean", "Edit include / option / plugin directly in main.bean"))) }
    // the lots of the accounts these entries post to (a copy: booking takes from them); the others aren't touched
    var inv: [String: [Lot]] = [:]
    for a in Set(r.entries.flatMap { $0.postings.map { $0.account } }) {
        if let lots = L?.inventory[a] { inv[a] = lots.map { $0.clone() } }
    }
    let defaultBooking = ((L?.options["booking_method"]?.first ?? nil) ?? "STRICT")
    let balanceTolerance = BalanceTolerance(options: L?.options ?? [:])
    func methodOf(_ a: String) -> String { (L?.accounts[a]?.booking ?? defaultBooking).uppercased() }
    func opened(_ a: String) -> Bool { r.entries.contains { $0.type == .open && $0.account == a } }
    for e in r.entries {
        if e.type == .txn {
            if let b = e.bad.first { errors.append(LedgerError(entry: e, msg: tr("无法解析：" + b, "Cannot parse: " + b))) }
            if e.postings.isEmpty { errors.append(LedgerError(entry: e, msg: tr("交易至少需要一条分录", "A transaction needs at least one posting"))) }
            var errs: [LedgerError] = []
            bookTxn(e, &inv, methodOf, &errs)
            interpolate(e, balanceTolerance, &errs)
            errors.append(contentsOf: errs)
            for (c, v) in balanceTolerance.unbalanced(e) {
                errors.append(LedgerError(entry: e, msg: tr("不平衡：差 \(fmtNum(v, 4)) \(c)", "Unbalanced by \(fmtNum(v, 4)) \(c)")))
            }
            for p in e.postings where p.account == personalAccount && postingPerson(p) == nil {
                errors.append(LedgerError(entry: e, msg: tr("个人往来没有注明是谁（person:）", "Personal receivable without a person (person:)"), soft: true))
            }
            if let L = L {
                for p in e.postings {
                    if let acc = L.accounts[p.account] {
                        errors += accountUseErrors(e, p, acc)
                    } else if !opened(p.account) {
                        var err = LedgerError(entry: e, msg: Said.notOpened(p.account))
                        err.accountMisuse = true
                        errors.append(err)
                    }
                }
            }
            applyInventory(e, &inv)
        } else if [.balance, .pad, .note, .document, .close].contains(e.type) {
            if let L = L {
                for a in [e.account, e.source].compactMap({ $0 }) where L.accounts[a] == nil && !opened(a) {
                    errors.append(LedgerError(entry: e, msg: Said.notOpened(a)))
                }
            }
        } else if e.type == .open, let L = L, let a = e.account, let ex = L.accounts[a], !ex.implicit {
            errors.append(LedgerError(entry: e, msg: tr("账户已经开立过：" + a, "Account already opened: " + a)))
        }
    }
    if r.entries.isEmpty && errors.isEmpty { errors.append(LedgerError(file: nil, line: nil, msg: tr("没有可以写入的内容", "Nothing to write"))) }
    let hard = errors.filter { !$0.soft }
    return CheckResult(ok: hard.isEmpty, errors: hard, warnings: errors.filter { $0.soft }, entries: r.entries, msg: hard.first?.msg)
}
