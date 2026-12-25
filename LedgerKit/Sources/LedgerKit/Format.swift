import Foundation

// MARK: - writing (matches the user's formatting: number ends at col 59)

public let NUM_END = 59

@inline(__always) func jsLen(_ s: String) -> Int { s.utf16.count }

public func numText(_ n: Double) -> String {
    // the decimals of its shortest form, always written out (JS's String() gives "1e-7" there, which has none)
    let s = jsNumberString(roundTo(n, 10))
    let d = s.split(separator: ".").count > 1 ? s.split(separator: ".")[1].count : 0
    return toFixed(n, max(2, min(d, 10)))
}

/// units: nil (left blank), or already-formatted text (a number or an expression)
public func fmtPostingLine(_ account: String, _ units: String?, _ currency: String?, _ suffix: String = "", flag: String? = nil) -> String {
    let left = "  " + (flag.map { $0 + " " } ?? "") + account
    guard let ns = units, !ns.isEmpty else {
        return left + (currency.map { $0.isEmpty ? "" : "  " + $0 } ?? "") + (suffix.isEmpty ? "" : " " + suffix)
    }
    let pad = max(2, NUM_END - jsLen(left) - jsLen(ns))
    return left + String(repeating: " ", count: pad) + ns + " " + (currency ?? "") + (suffix.isEmpty ? "" : " " + suffix)
}

/// only quotes are escaped: Beancount reads every other backslash as it is
/// `s` as a Beancount string that reads back as `s`: a backslash, a quote and the control characters Beancount
/// unescapes are written escaped (a tab stays as it is: Beancount reads it back the same)
public func quoted(_ s: String?) -> String {
    var out = String.UnicodeScalarView()
    out.append("\"")
    for c in (s ?? "").unicodeScalars {
        switch c {
        case "\\": out.append(contentsOf: "\\\\".unicodeScalars)
        case "\"": out.append(contentsOf: "\\\"".unicodeScalars)
        case "\n": out.append(contentsOf: "\\n".unicodeScalars)
        case "\r": out.append(contentsOf: "\\r".unicodeScalars)
        case "\u{0C}": out.append(contentsOf: "\\f".unicodeScalars)
        case "\u{08}": out.append(contentsOf: "\\b".unicodeScalars)
        default: out.append(c)
        }
    }
    out.append("\"")
    return String(out)
}

private let plainMetaRE = try! NSRegularExpression(pattern: #"^(\d{4}-\d{2}-\d{2}|TRUE|FALSE|-?[\d.]+(\s+[A-Z][A-Z0-9'._-]*)?)$"#)

/// a metadata line; `v` is plain text (quoted unless it reads as a number, date, amount or TRUE / FALSE), or
/// already a quoted string ("\"4200…\"", for text that only looks like a number and must stay text)
func metaLine(_ indent: String, _ k: String, _ v: String) -> String {
    if v.count >= 2, v.hasPrefix("\""), v.hasSuffix("\"") { return "\(indent)\(k): \(v)" }
    let plain = plainMetaRE.firstMatch(in: v, range: NSRange(v.startIndex..., in: v)) != nil
    return "\(indent)\(k): \(plain ? v : quoted(v))"
}

public struct TxPosting {
    public var account: String
    public var units: String?
    public var currency: String?
    public var flag: String?
    public var cost: String?      // "335.5 USD" or "{...}"
    public var price: String?     // "@ 1.19 HKD" or "1.19 HKD"
    public var priceTotal: Double?
    public var priceCcy: String?
    public var meta: [(String, String)] = []
    public var suffix: String?    // appended after the posting (per-unit @ for fx spends)

    public init(account: String, units: String? = nil, currency: String? = nil, flag: String? = nil, cost: String? = nil, price: String? = nil) {
        self.account = account; self.units = units; self.currency = currency; self.flag = flag; self.cost = cost; self.price = price
    }
    public init(account: String, amount: Double, currency: String) {
        self.account = account; self.units = numText(amount); self.currency = currency
    }
}

public struct TxDraft {
    public var date: String
    public var flag: String = "*"
    public var payee: String = ""
    public var narration: String = ""
    public var hasPayee: Bool = true
    public var tags: [String] = []
    public var links: [String] = []
    public var meta: [(String, String)] = []
    public var postings: [TxPosting] = []
    public init(date: String) { self.date = date }
}

public func formatTxn(_ tx: TxDraft) -> String {
    var head = [tx.date, tx.flag.isEmpty ? "*" : tx.flag]
    if !tx.payee.isEmpty || tx.hasPayee { head.append(quoted(tx.payee)) }
    head.append(quoted(tx.narration))
    for t in tx.tags { head.append("#" + t) }
    for l in tx.links { head.append("^" + l) }
    var lines = [head.joined(separator: " ")]
    for (k, v) in tx.meta { lines.append(metaLine("  ", k, v)) }
    for p in orderedPostings(tx.postings) {
        var sfx: [String] = []
        if let c = p.cost, !c.isEmpty { sfx.append(c.hasPrefix("{") ? c : "{\(c)}") }
        if let pr = p.price, !pr.isEmpty { sfx.append(pr.hasPrefix("@") ? pr : "@ \(pr)") }
        // written with the places it has (12.345 KWD stays 12.345), at least two, as an amount is
        if let pt = p.priceTotal { sfx.append("@@ \(numText(pt)) \(p.priceCcy ?? "")") }
        if let s = p.suffix, !s.isEmpty { sfx.append(s) }
        lines.append(fmtPostingLine(p.account, p.units, p.currency, sfx.joined(separator: " "), flag: p.flag))
        for (k, v) in p.meta { lines.append(metaLine("    ", k, v)) }
    }
    return lines.joined(separator: "\n")
}

// MARK: - posting order

/// The order every transaction is written in: Expenses / Income / Equity lines first (as given), then the
/// Assets / Liabilities lines that receive money (amount ≥ 0), then those that pay (amount < 0). A posting left
/// without an amount takes the sign Beancount will fill it with. When a sign can't be told (an expression, two
/// blank amounts, mixed currencies around a blank one) the postings are left as given.
public func orderedPostings(_ ps: [TxPosting]) -> [TxPosting] {
    guard ps.count > 1 else { return ps }
    func isBalanceSheet(_ a: String) -> Bool { a.hasPrefix("Assets:") || a.hasPrefix("Liabilities:") }
    var signs: [Double?] = ps.map { postingNumber($0.units) }
    let blank = ps.indices.filter { (ps[$0].units ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
    if blank.count > 1 { return ps }
    if let b = blank.first {
        if isBalanceSheet(ps[b].account) {
            guard let w = weightOfOthers(ps, except: b) else { return ps }
            signs[b] = -w
        } else {
            signs[b] = 0
        }
    }
    for i in ps.indices where isBalanceSheet(ps[i].account) && signs[i] == nil { return ps }
    let cats = ps.indices.filter { !isBalanceSheet(ps[$0].account) }
    let recv = ps.indices.filter { isBalanceSheet(ps[$0].account) && signs[$0]! >= 0 }
    let pay = ps.indices.filter { isBalanceSheet(ps[$0].account) && signs[$0]! < 0 }
    return (cats + recv + pay).map { ps[$0] }
}

/// a plain number ("-1,234.50"), or nil for a blank or an expression
private func postingNumber(_ s: String?) -> Double? {
    guard let t = s?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return nil }
    let c = t.replacingOccurrences(of: ",", with: "")
    guard c.range(of: #"^[+-]?(\d+\.?\d*|\.\d+)$"#, options: .regularExpression) != nil else { return nil }
    return Double(c)
}

/// "335.5 USD", "{335.5 USD}", "{{671 USD}}", "@ 1.19 HKD", "@@ 20.00 CNY" → (number, currency)
private func amountIn(_ s: String) -> (Double, String)? {
    let parts = s.split(whereSeparator: { "{}@ ".contains($0) }).map(String.init)
    guard parts.count == 2, let n = postingNumber(parts[0]) else { return nil }
    return (n, parts[1])
}

/// what the other postings weigh together (at cost or price), when they all weigh in one currency
private func weightOfOthers(_ ps: [TxPosting], except b: Int) -> Double? {
    var total = 0.0
    var curs = Set<String>()
    for (i, p) in ps.enumerated() where i != b {
        guard let n = postingNumber(p.units) else { return nil }
        let sign: Double = n < 0 ? -1 : 1
        let cost = p.cost?.trimmingCharacters(in: .whitespaces) ?? ""
        // a price is either `price` ("1.19 HKD" / "@ 1.19 HKD" / "@@ …") or an @ written as the suffix
        let given = p.price?.trimmingCharacters(in: .whitespaces) ?? ""
        let tail = p.suffix?.trimmingCharacters(in: .whitespaces) ?? ""
        let price = !given.isEmpty ? given : (tail.hasPrefix("@") ? tail : "")
        if !cost.isEmpty {
            guard let (v, c) = amountIn(cost) else { return nil }
            total += cost.hasPrefix("{{") ? sign * abs(v) : n * v
            curs.insert(c)
        } else if let pt = p.priceTotal {
            total += sign * abs(pt)
            curs.insert(p.priceCcy ?? "")
        } else if !price.isEmpty {
            guard let (v, c) = amountIn(price) else { return nil }
            total += price.hasPrefix("@@") ? sign * abs(v) : n * v
            curs.insert(c)
        } else {
            total += n
            curs.insert(p.currency ?? "")
        }
    }
    return curs.count == 1 ? total : nil
}

/// JS `text.replace(/\s+$/, '')`
func trimTrailing(_ text: String) -> String {
    var s = Substring(text)
    while let last = s.unicodeScalars.last, isWS(last) { s = s.dropLast() }
    return String(s)
}

private let NUMP = #"-?[0-9][0-9,]*(?:\.[0-9]+)?"#
private let CURP = #"[A-Z][A-Z0-9'._\-]*"#
private let postRE = try! NSRegularExpression(pattern: #"^(\s+)((?:[!*&#?%PSTCURM]\s+)?[A-Z\p{Lu}][^\s]*)\s+("# + NUMP + #")\s+("# + CURP + #")(\s.*)?$"#)
private let dirRE = try! NSRegularExpression(pattern: #"^([0-9]{4}-[0-9]{2}-[0-9]{2}\s+(?:balance\s+\S+|price\s+\S+))\s+("# + NUMP + #")(\s*~\s*"# + NUMP + #")?\s+("# + CURP + #")(\s.*)?$"#)
private let flagPrefixRE = try! NSRegularExpression(pattern: #"^[!*&#?%PSTCURM]\s+"#)

private func group(_ m: NSTextCheckingResult, _ k: Int, _ s: String) -> String? {
    let r = m.range(at: k)
    guard r.location != NSNotFound, let rr = Range(r, in: s) else { return nil }
    return String(s[rr])
}
private func replaceFirst(_ re: NSRegularExpression, _ s: String, _ with: String) -> String {
    re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: with)
}
private let firstWS = try! NSRegularExpression(pattern: #"\s+"#)
private func collapseFirstWS(_ s: String) -> String {
    guard let m = firstWS.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) else { return s }
    return (s as NSString).replacingCharacters(in: m.range, with: " ")
}

/// Re-align plain-number amounts to the ledger's column (postings, balance, price lines).
/// Never changes content: expressions, comments and anything unrecognised are left alone.
public func alignText(_ text: String) -> String {
    text.components(separatedBy: "\n").map { l -> String in
        let full = NSRange(location: 0, length: (l as NSString).length)
        if let m = postRE.firstMatch(in: l, range: full), let acctPart = group(m, 2, l) {
            let bare = replaceFirst(flagPrefixRE, acctPart, "")
            if accountLength(scalars(bare), 0) > 0 {
                let num = group(m, 3, l)!, cur = group(m, 4, l)!
                let rest = group(m, 5, l)
                let left = "  " + collapseFirstWS(acctPart)
                let pad = max(2, NUM_END - jsLen(left) - jsLen(num))
                return left + String(repeating: " ", count: pad) + num + " " + cur + (rest != nil ? " " + rest!.trimmingCharacters(in: .whitespaces) : "")
            }
        }
        if let m = dirRE.firstMatch(in: l, range: full) {
            let left = group(m, 1, l)!.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            let num = group(m, 2, l)!
            let tol = group(m, 3, l)
            let cur = group(m, 4, l)!
            let rest = group(m, 5, l)
            let pad = max(1, NUM_END - jsLen(left) - jsLen(num))
            let tolText = tol.map { " ~ " + $0.replacingOccurrences(of: #"[\s~]"#, with: "", options: .regularExpression) } ?? ""
            return left + String(repeating: " ", count: pad) + num + tolText + " " + cur + (rest != nil ? " " + rest!.trimmingCharacters(in: .whitespaces) : "")
        }
        return l
    }.joined(separator: "\n")
}

// MARK: - edits applied to repo files (pending queue); the edits themselves are in AdzukiEdit.swift

public struct Op: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case insert, remove, link, include, balance, deleteFile, replace, rename, renamePayee, write }
    public var id = UUID()
    public var kind: Kind
    public var path: String
    public var date: String?
    public var text: String?
    public var old: String?
    public var line: String?          // include line / balance line
    public var headerLine: Int?
    public var header: String?
    public var link: String?
    public var add: String?
    public var account: String?
    public var currency: String?
    public var replace: Bool?
    public var label: String?
    public var summary: String?
    public var amountText: String?
    public var silent: Bool?
    public var failed: String?
    /// kept on this device only (the pre-commit check found a problem); never pushed until released
    public var held: String?
    /// ops kept together by one decision are released together
    public var heldGroup: UUID?
    /// held groups this change makes valid again: released and pushed together with it
    public var releases: [UUID]?
    /// an insert that is an entry moved by an edit (a new date): the text of the entry it takes the place of
    public var moves: String?
    /// 1-based first line of the entry a remove or replace must change when the same text occurs more than once.
    /// Absent on edits queued before this was recorded: those still change the first copy.
    public var anchorLine: Int?

    public init(kind: Kind, path: String) { self.kind = kind; self.path = path }
}

public struct ConflictError: Error, LocalizedError {
    public let label: String
    public var errorDescription: String? { tr("要修改的交易在 GitHub 上已经变了：\(label)。请在设置里删除这一项后重新编辑。", "The entry being changed was modified on GitHub: \(label). Remove this item in Settings and edit again.") }
}

public func applyOps(_ text0: String, path: String, ops: [Op], strict: Bool = false) throws -> String {
    var text = text0
    for op in ops where op.path == path && op.failed == nil {
        switch op.kind {
        case .insert: text = insertEntry(text, op.text ?? "", op.date ?? "")
        case .link: text = addLinkToHeader(text, op) ?? text
        case .include: if let l = op.line, !text.contains(l), !includeCovers(text, l) { text = addInclude(text, l) }
        case .remove:
            if let r = applyRemove(text, op) { text = r }
            else if strict { throw ConflictError(label: op.label ?? "") }
        case .balance: text = insertBalance(text, op)
        case .deleteFile: break
        case .replace:
            if let r = applyRemove(text, op) { text = r }
            else if strict { throw ConflictError(label: op.label ?? "") }
        case .rename: text = renameAccount(text, from: op.old ?? "", to: op.text ?? "")
        case .renamePayee: text = renamePayee(text, from: op.old ?? "", to: op.text ?? "")
        case .write: text = op.text ?? ""
        }
    }
    return text
}

/// a remove op: a whole entry (`old`) or a single directive line (`line`, e.g. a balance assertion)
public func applyRemove(_ text: String, _ op: Op) -> String? {
    if op.kind == .replace { return replaceBlock(text, op.old ?? "", op.text ?? "", anchorLine: op.anchorLine) }
    if let l = op.line { return removeLine(text, l) }
    return removeBlock(text, op.old ?? "", anchorLine: op.anchorLine)
}

/// Replacing `e` with `text`, or removing it when `text` is nil: anchored to its first line, so an identical copy
/// elsewhere in the file (two of the same coffee on one day) is left alone.
public func entryOp(_ e: Entry, text: String?) -> Op {
    var op = Op(kind: text == nil ? .remove : .replace, path: e.file)
    op.old = e.src
    op.text = text
    op.date = e.date
    op.anchorLine = e.line
    return op
}

/// Edits of one file made against the same text, ordered from the bottom up: one that adds or drops lines then
/// leaves the lines the later ones are anchored to where they were. Other files keep their order.
public func bottomUp(_ ops: [Op]) -> [Op] {
    ops.enumerated().sorted { a, b in
        guard a.element.path == b.element.path else { return a.offset < b.offset }
        let x = a.element.anchorLine ?? 0, y = b.element.anchorLine ?? 0
        return x != y ? x > y : a.offset < b.offset
    }.map(\.element)
}

public func balanceLine(_ date: String, _ account: String, _ amount: Double, _ currency: String) -> String {
    let left = "\(date) balance \(account)"
    let ns = numText(amount)
    return left + String(repeating: " ", count: max(1, NUM_END - jsLen(left) - jsLen(ns))) + ns + " " + currency
}

/// whether a wildcard include in `text` already reads the file `line` includes (both relative to that file):
/// Beancount globs every include, so a second line for it reads the file twice ("Duplicate filename parsed")
func includeCovers(_ text: String, _ line: String) -> Bool {
    guard let target = line.components(separatedBy: "\"").dropFirst().first else { return false }
    let file = normalizePath(target)
    return parseFile(text, file: "").includes.contains { inc in
        inc.contains { "*?[".contains($0) } && !inc.hasPrefix("/") && globMatch(normalizePath(inc), file)
    }
}

/// Put entries of one file in a new order, in the stretch of the file they take up.
/// `ranges` are their lines (start…end, inclusive) in file order; `order[i]` is the entry going to the i-th place.
/// Whatever lies between them (blank lines, a balance assertion, a comment) stays where it is.
/// Returns that stretch before and after, for a replace op; nil when the ranges don't fit the text.
public func reorderBlocks(_ text: String, ranges: [(start: Int, end: Int)], order: [Int]) -> (old: String, new: String)? {
    let lines = text.components(separatedBy: "\n")
    guard ranges.count > 1, order.count == ranges.count, Set(order) == Set(ranges.indices),
          let first = ranges.first, let last = ranges.last, first.start >= 0, last.end < lines.count else { return nil }
    for k in 1..<ranges.count where ranges[k].start <= ranges[k - 1].end { return nil }
    let blocks = ranges.map { Array(lines[$0.start...$0.end]) }
    let gaps = (0..<ranges.count - 1).map { k in Array(lines[(ranges[k].end + 1)..<ranges[k + 1].start]) }
    var out: [String] = []
    for (i, j) in order.enumerated() {
        out += blocks[j]
        if i < gaps.count { out += gaps[i] }
    }
    let old = lines[first.start...last.end].joined(separator: "\n")
    return (old, out.joined(separator: "\n"))
}
