import XCTest
@testable import LedgerKit

/// the text of a quoted Beancount string ("a \"b\"" → a "b")
func unquote(_ q: String) -> String {
    var s = q
    if s.hasPrefix("\""), s.hasSuffix("\""), s.count >= 2 { s = String(s.dropFirst().dropLast()) }
    var out = String.UnicodeScalarView(), esc = false
    for c in s.unicodeScalars {
        if esc { out.append(unescaped(c)); esc = false } else if c == "\\" { esc = true } else { out.append(c) }
    }
    return String(out)
}

/// The edits as LedgerKit made them before adzuki did (up to 1.0.18). Kept only to compare: the queue on a phone holds
/// edits, not texts, so the same edit has to give the same text whichever version makes it.
private enum Before {
    static func leadingDate(_ l: String) -> String? {
        let s = scalars(l)
        guard s.count >= 11, let d = dateAt(s, 0), s[4] == "-", s[7] == "-", isWS(s[10]) else { return nil }
        return d
    }
    static func startsWithYear(_ l: String) -> Bool {
        let s = scalars(l)
        return s.count >= 5 && isDigit(s[0]) && isDigit(s[1]) && isDigit(s[2]) && isDigit(s[3]) && s[4] == "-"
    }
    static func startsIndented(_ l: String) -> Bool { l.hasPrefix(" ") || l.hasPrefix("\t") }
    static func blank(_ l: String) -> Bool { l.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// insert a formatted entry into a file, keeping date order
    /// (after the last dated entry whose date <= new date)
    static func insertEntry(_ text: String, _ entryText: String, _ date: String) -> String {
        let lines = trimTrailing(text).components(separatedBy: "\n")
        if lines.count == 1 && lines[0].isEmpty { return entryText + "\n" }
        var blocks: [(i: Int, date: String)] = []
        for (i, l) in lines.enumerated() { if let d = leadingDate(l) { blocks.append((i, d)) } }
        var lastLE = -1
        for (b, blk) in blocks.enumerated() where blk.date <= date { lastLE = b }
        let entryLines = entryText.components(separatedBy: "\n")
        var insertAt: Int
        if lastLE == -1 {
            if let first = blocks.first {
                insertAt = first.i
                return (Array(lines[..<insertAt]) + entryLines + [""] + Array(lines[insertAt...])).joined(separator: "\n") + "\n"
            }
            insertAt = lines.count
        } else {
            var j = blocks[lastLE].i + 1
            while j < lines.count && !blank(lines[j]) && !startsWithYear(lines[j]) && startsIndented(lines[j]) { j += 1 }
            insertAt = j
        }
        let before = Array(lines[..<insertAt])
        var after = Array(lines[insertAt...])
        while let f = after.first, blank(f) { after.removeFirst() }
        // single-line directives in a run of single-line directives (balance/price/open) stay compact
        let single = !entryText.contains("\n")
        let prevSingle = !before.isEmpty && startsWithYear(before[before.count - 1])
        let nextSingle = !after.isEmpty && startsWithYear(after[0]) && !(after.count > 1 && startsIndented(after[1]))
        let sepBefore: [String] = single && prevSingle ? [] : [""]
        let sepAfter: [String] = after.isEmpty ? [] : (single && nextSingle ? [] : [""])
        return (before + sepBefore + entryLines + sepAfter + after).joined(separator: "\n") + "\n"
    }

    static func trimEndStr(_ s: Substring) -> String {
        var x = s
        while let last = x.unicodeScalars.last, isWS(last) { x = x.dropLast() }
        return String(x)
    }

    /// remove the first line equal to `line` (ignoring trailing spaces), leaving blank lines alone
    static func removeLine(_ text: String, _ line: String) -> String? {
        var lines = text.components(separatedBy: "\n")
        let want = trimEndStr(Substring(line))
        guard !want.isEmpty, let i = lines.firstIndex(where: { trimEndStr(Substring($0)) == want }) else { return nil }
        lines.remove(at: i)
        return lines.joined(separator: "\n")
    }

    /// where `old` occurs, line by line, ignoring trailing spaces
    static func blockHits(_ lines: [String], _ ol: [String]) -> [Int] {
        guard !ol.isEmpty, ol.count <= lines.count else { return [] }
        var hits: [Int] = []
        var i = 0
        while i + ol.count <= lines.count {
            var ok = true
            for k in 0..<ol.count where trimEndStr(Substring(lines[i + k])) != ol[k] { ok = false; break }
            if ok { hits.append(i) }
            i += 1
        }
        return hits
    }

    /// `anchorLine` is the 1-based first line. Several copies: only the one that still starts there.
    /// One copy: that copy, even if its line has moved. No anchor: the first copy, as edits queued earlier did.
    static func pickBlock(_ hits: [Int], anchorLine: Int?) -> Int? {
        if let anchorLine {
            let i = anchorLine - 1
            if hits.contains(i) { return i }
            return hits.count == 1 ? hits[0] : nil
        }
        return hits.first
    }

    /// replace an entry (matched line by line, ignoring trailing spaces) with new text, in place
    static func replaceBlock(_ text: String, _ old: String, _ new: String, anchorLine: Int? = nil) -> String? {
        var lines = text.components(separatedBy: "\n")
        let ol = old.components(separatedBy: "\n").map { trimEndStr(Substring($0)) }
        guard !ol.isEmpty, !old.isEmpty, let i = pickBlock(blockHits(lines, ol), anchorLine: anchorLine) else { return nil }
        lines.replaceSubrange(i..<i + ol.count, with: new.components(separatedBy: "\n"))
        return lines.joined(separator: "\n")
    }

    static func accountRegex(_ name: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}:\\-])" + NSRegularExpression.escapedPattern(for: name) + "(?![\\p{L}\\p{N}\\-])")
    }

    /// rename an account (and its sub-accounts) everywhere in a file
    static func renameAccount(_ text: String, from: String, to: String) -> String {
        guard !from.isEmpty, !to.isEmpty, from != to, let re = accountRegex(from) else { return text }
        return re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length),
                                           withTemplate: NSRegularExpression.escapedTemplate(for: to))
    }

    /// a transaction header with a payee: `2026-10-01 * "payee" "narration"`; group 1 is the payee's quoted text
    static let payeeHeaderRE = try! NSRegularExpression(pattern: #"^\d{4}-\d{2}-\d{2}[ \t]+(?:\*|!|txn|[A-Z?#%&])[ \t]+("(?:[^"\\]|\\.)*")[ \t]+"(?:[^"\\]|\\.)*""#, options: [.anchorsMatchLines])
    /// `payee: "…"` metadata (subscriptions name the payee their charges come from this way)
    static let payeeMetaRE = try! NSRegularExpression(pattern: #"^([ \t]+payee:[ \t]*)("(?:[^"\\]|\\.)*")"#, options: [.anchorsMatchLines])

    /// ranges of the quoted payees equal to `name`: on transaction headers, and in `payee:` metadata
    static func payeeRanges(_ text: String, _ name: String) -> [NSRange] {
        let ns = text as NSString, all = NSRange(location: 0, length: ns.length)
        var out: [NSRange] = []
        for re in [payeeHeaderRE, payeeMetaRE] {
            let g = re === payeeHeaderRE ? 1 : 2
            for m in re.matches(in: text, range: all) where unquote(ns.substring(with: m.range(at: g))) == name {
                out.append(m.range(at: g))
            }
        }
        return out.sorted { $0.location > $1.location }
    }

    /// every transaction paid to / received from `from` (and subscriptions naming it) now names `to`; nothing else
    /// on the lines changes
    static func renamePayee(_ text: String, from: String, to: String) -> String {
        guard !from.isEmpty, !to.trimmingCharacters(in: .whitespaces).isEmpty, from != to else { return text }
        let m = NSMutableString(string: text)
        for r in payeeRanges(text, from) { m.replaceCharacters(in: r, with: quoted(to)) }
        return m as String
    }

    /// how many headers and `payee:` lines name `name` in a file
    static func countPayee(_ text: String, _ name: String) -> Int { payeeRanges(text, name).count }

    /// how many times an account (or its sub-accounts) appears in a file
    static func countAccount(_ text: String, _ name: String) -> Int {
        guard let re = accountRegex(name) else { return 0 }
        return re.numberOfMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    static func removeBlock(_ text: String, _ old: String, anchorLine: Int? = nil) -> String? {
        var lines = text.components(separatedBy: "\n")
        let ol = old.components(separatedBy: "\n").map { trimEndStr(Substring($0)) }
        guard let i = pickBlock(blockHits(lines, ol), anchorLine: anchorLine) else { return nil }
        var n = ol.count
        var start = i
        if i + n < lines.count && blank(lines[i + n]) { n += 1 }
        else if i > 0 && blank(lines[i - 1]) { start -= 1; n += 1 }
        lines.removeSubrange(start..<start + n)
        return lines.joined(separator: "\n")
    }

    static func insertBalance(_ text: String, _ op: Op) -> String {
        var lines = trimTrailing(text).components(separatedBy: "\n")
        let account = op.account ?? "", date = op.date ?? "", line = op.line ?? ""
        let acc = NSRegularExpression.escapedPattern(for: account)
        if op.replace == true, let cur = op.currency {
            let same = try! NSRegularExpression(pattern: "^\(NSRegularExpression.escapedPattern(for: date))\\s+balance\\s+\(acc)\\s[^;]*?\\s\(NSRegularExpression.escapedPattern(for: cur))(\\s|;|$)")
            if let i = lines.firstIndex(where: { same.firstMatch(in: $0, range: NSRange(location: 0, length: ($0 as NSString).length)) != nil }) {
                lines[i] = line
                return lines.joined(separator: "\n") + "\n"
            }
        }
        let re = try! NSRegularExpression(pattern: "^[0-9]{4}-[0-9]{2}-[0-9]{2}\\s+balance\\s+\(acc)\\s")
        let match = { (l: String) in re.firstMatch(in: l, range: NSRange(location: 0, length: (l as NSString).length)) != nil }
        var last = -1
        for (i, l) in lines.enumerated() where match(l) && String(l.prefix(10)) <= date { last = i }
        if last < 0 { for (i, l) in lines.enumerated() where match(l) { last = i } }
        if last >= 0 { lines.insert(line, at: last + 1) } else { lines.append(""); lines.append(line) }
        return lines.joined(separator: "\n") + "\n"
    }

    static func addLinkToHeader(_ text: String, _ op: Op) -> String? {
        var lines = text.components(separatedBy: "\n")
        guard let header = op.header else { return nil }
        var idx = -1
        if let ln = op.headerLine, ln - 1 >= 0, ln - 1 < lines.count, lines[ln - 1] == header { idx = ln - 1 }
        else if let k = lines.firstIndex(of: header) { idx = k }
        if idx < 0 { return nil }
        let add = op.add ?? " ^" + (op.link ?? "")
        let lastWord = add.trimmingCharacters(in: .whitespaces).components(separatedBy: " ").last ?? ""
        // whole words only: ^trip is not already there just because ^trip-2026 is
        if lines[idx].split(whereSeparator: { $0 == " " || $0 == "\t" }).contains(where: { String($0) == lastWord }) { return text }
        lines[idx] = trimTrailing(lines[idx]) + add
        return lines.joined(separator: "\n")
    }

    static func addInclude(_ text: String, _ line: String) -> String {
        var lines = text.components(separatedBy: "\n")
        var last = -1
        // put it after the include lines for the same folder (e.g. the other years)
        let target = line.components(separatedBy: "\"").dropFirst().first ?? ""
        let dir = target.range(of: "/", options: .backwards).map { String(target[..<$0.upperBound]) } ?? ""
        for (i, l) in lines.enumerated() where l.hasPrefix("include") {
            let p = l.components(separatedBy: "\"").dropFirst().first ?? ""
            let pdir = p.range(of: "/", options: .backwards).map { String(p[..<$0.upperBound]) } ?? ""
            if pdir == dir { last = i }
        }
        if last < 0 {
            return trimTrailing(text) + "\n" + line + "\n"
        }
        lines.insert(line, at: last + 1)
        return lines.joined(separator: "\n")
    }
}

final class AdzukiEditTests: XCTestCase {
    /// the same numbers each run
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private static let odd = [
        "", " ", "\t", "\r", "; comment", "option \"title\" \"x\"", "include \"journals/2026.bean\"", "include \"prices.bean\"",
        "2026-02-30", "2026-02-03 ", "2026/02/03 * \"a\"", "2026-02-03 balance Assets:Bank  1 CNY", "2026-02-03 balance  Assets:Bank 1 CNY ; USD",
        "2026-02-03 balance Assets:Bank 1 USD;x", "2026-02-03 balance Assets:Bank:Sub 1 CNY", "2026-02-01 price EUR 8 CNY",
        "2026-02-04 * \"caf\u{e9}\" \"x\" ^trip", "2026-02-04 * \"cafe\u{301}\" \"x\" ^trip-2", "2026-02-04 txn \"caf\u{e9}\"\t\"two", "lines\"",
        "2026-02-05 ! \"a \\\"b\\\"\" \"\"", "  payee: \"caf\u{e9}\"", "\tpayee:\"a \\\"b\\\"\"", "  Assets:Bank  -1 CNY", "  Assets:Bank:Sub  1 CNY",
        "  note: \"Assets:Bank\"", "  Assets:Bank-2  1 CNY", "  资产Assets:Bank 1 CNY", "\u{3000}", "\u{a0}x", "2026-02-06 * \"\u{1F600}\" \"n\"\u{2028}2026-02-06 * \"caf\u{e9}\" \"m\"",
    ]
    private static let accounts = ["Assets:Bank", "Assets:Bank:Sub", "Assets", "Expenses:Food", ""]
    private static let payees = ["caf\u{e9}", "cafe\u{301}", "a \"b\"", "x", "", " ", "A\\B\r\t"]

    /// a text of a few entries and odd lines, some of them twice
    private func text(_ d: inout Dice, _ lines: [String]) -> [String] {
        var out: [String] = []
        for _ in 0..<Int.random(in: 0...12, using: &d) {
            if Int.random(in: 0..<3, using: &d) == 0 {
                out.append(Self.odd.randomElement(using: &d)!)
            } else {
                let i = Int.random(in: 0..<lines.count, using: &d)
                out += lines[i..<min(lines.count, i + Int.random(in: 1...5, using: &d))]
            }
            if Int.random(in: 0..<4, using: &d) == 0, !out.isEmpty {
                let i = Int.random(in: 0..<out.count, using: &d)
                out += out[i..<min(out.count, i + 3)]
            }
            if Int.random(in: 0..<6, using: &d) == 0, let l = out.popLast() { out.append(l + [" ", "\t", "\r", "  \r"].randomElement(using: &d)!) }
        }
        return out
    }

    func testSameTextAsBefore() throws {
        var lines: [String] = []
        for f in ["realistic/accounts/balance.bean", "realistic/main.bean"] {
            guard let t = try? String(contentsOf: fixtureURL(f), encoding: .utf8) else { continue }
            lines += t.components(separatedBy: "\n")
        }
        XCTAssertGreaterThan(lines.count, 20)
        var d = Dice(state: 1)
        var changed: [String: Int] = [:]
        func same(_ what: String, _ text: String, _ new: String?, _ old: String?) -> Bool {
            if let new, new != text { changed[what, default: 0] += 1 }
            // scalar by scalar: == takes two ways of writing an accent as one
            if new.map({ Array($0.unicodeScalars) }) == old.map({ Array($0.unicodeScalars) }) { return true }
            XCTFail("\(what)\n\(text.debugDescription)\nadzuki \(new.debugDescription)\nbefore \(old.debugDescription)")
            return false
        }
        for n in 0..<20_000 {
            let ls = text(&d, lines), t = ls.joined(separator: "\n")
            // a stretch of it, as it is or a little different
            var old = ""
            var at: Int?
            if !ls.isEmpty {
                let i = Int.random(in: 0..<ls.count, using: &d)
                old = ls[i..<min(ls.count, i + Int.random(in: 1...4, using: &d))].joined(separator: "\n")
                at = [nil, i + 1, i + 1, i + 2, 0, -1].randomElement(using: &d)!
                if Int.random(in: 0..<8, using: &d) == 0 { old += "x" }
                if Int.random(in: 0..<8, using: &d) == 0 { old += " " }
            }
            let new = Self.odd.randomElement(using: &d)! + ["", "\n  Expenses:Food  1 CNY\n  Assets:Bank"].randomElement(using: &d)!
            let date = ["2020-01-01", "2026-02-03", "2026-02-05", "2099-01-01", ""].randomElement(using: &d)!
            let from = Self.accounts.randomElement(using: &d)!, to = ["Assets:New", "Assets:$1\\N", "", "Assets:Bank"].randomElement(using: &d)!
            let payee = Self.payees.randomElement(using: &d)!, payee2 = Self.payees.randomElement(using: &d)!
            var op = Op(kind: .balance, path: "x")
            // every balance op names its account; without one the old search took any line with two spaces after "balance"
            op.line = "2026-02-03 balance Assets:Bank 9 CNY"; op.date = date; op.account = from.isEmpty ? "Income:None" : from
            op.currency = ["CNY", "USD", nil].randomElement(using: &d)!; op.replace = [true, false, nil].randomElement(using: &d)!
            op.header = [ls.randomElement(using: &d), nil].randomElement(using: &d)!; op.headerLine = at
            op.link = "trip"; op.add = [nil, " #paid ^trip"].randomElement(using: &d)!
            let line = ls.randomElement(using: &d) ?? ""
            let include = ["include \"journals/2027.bean\"", "include \"a.bean\""].randomElement(using: &d)!
            guard same("insert", t, insertEntry(t, new, date), Before.insertEntry(t, new, date)),
                  same("remove", t, removeBlock(t, old, anchorLine: at), Before.removeBlock(t, old, anchorLine: at)),
                  same("replace", t, replaceBlock(t, old, new, anchorLine: at), Before.replaceBlock(t, old, new, anchorLine: at)),
                  same("line", t, removeLine(t, line), Before.removeLine(t, line)),
                  same("link", t, addLinkToHeader(t, op), Before.addLinkToHeader(t, op)),
                  same("include", t, addInclude(t, include), Before.addInclude(t, include)),
                  same("balance", t, insertBalance(t, op), Before.insertBalance(t, op)),
                  same("account", t, renameAccount(t, from: from, to: to), Before.renameAccount(t, from: from, to: to)),
                  same("payee", t, renamePayee(t, from: payee, to: payee2), Before.renamePayee(t, from: payee, to: payee2)) else { return XCTFail("text \(n)") }
            // no name: the old count took every gap between words, though a rename from "" did nothing; now 0
            XCTAssertEqual(countAccount(t, from), from.isEmpty ? 0 : Before.countAccount(t, from))
            XCTAssertEqual(countPayee(t, payee), Before.countPayee(t, payee))
        }
        // each kind of edit was really made, often
        for what in ["insert", "remove", "replace", "line", "link", "include", "balance", "account", "payee"] {
            XCTAssertGreaterThan(changed[what] ?? 0, 500, what)
        }
    }

    /// a queue saved by 1.0.18 is read and gives the text it gave there
    func testQueueSavedBefore() throws {
        let saved = """
        [{"id":"6F0C1B1E-0000-4000-8000-000000000001","kind":"insert","path":"2026.bean","date":"2026-02-02","text":"2026-02-02 * \\"Shop\\" \\"tea\\"\\n  Expenses:Food  5 CNY\\n  Assets:Bank"},
         {"id":"6F0C1B1E-0000-4000-8000-000000000002","kind":"replace","path":"2026.bean","old":"2026-02-01 note Assets:Bank \\"a\\"","text":"2026-02-01 note Assets:Bank \\"b\\"","anchorLine":3},
         {"id":"6F0C1B1E-0000-4000-8000-000000000003","kind":"link","path":"2026.bean","headerLine":5,"header":"2026-02-02 * \\"Shop\\" \\"tea\\"","link":"trip"}]
        """
        let ops = try JSONDecoder().decode([Op].self, from: Data(saved.utf8))
        let text = "2026-02-01 note Assets:Bank \"a\"\n\n2026-02-01 note Assets:Bank \"a\"\n"
        XCTAssertEqual(try applyOps(text, path: "2026.bean", ops: ops, strict: true),
                       "2026-02-01 note Assets:Bank \"a\"\n\n2026-02-01 note Assets:Bank \"b\"\n\n2026-02-02 * \"Shop\" \"tea\" ^trip\n  Expenses:Food  5 CNY\n  Assets:Bank\n")
    }
}
