import Foundation

/// adzuki reports Beancount's errors in Beancount's words; this tells each in the app's (`Said`), with what the app
/// can do about it (`fix`, `accountMisuse`, `balanceFailed`). A message not listed is shown as Beancount wrote it.
final class AdzukiErrors {
    private let L: Ledger, root: String, listed: Bool
    /// `listed`: the repository's files were listed (without them no documents folder can be looked through)
    init(_ L: Ledger, root: String, listed: Bool) { self.L = L; self.root = root; self.listed = listed }

    private lazy var firstUse = currencyFirstUses(L).first
    private lazy var repeats: [ObjectIdentifier: Entry] = Dictionary(duplicates(L).map { (ObjectIdentifier($0.0), $0.1) }, uniquingKeysWith: { a, _ in a })

    /// `entry` is the one the error is on, when it starts at the error's line
    func error(message: String, file: String?, line: Int?, entry: Entry?) -> LedgerError {
        var e = entry.map { LedgerError(entry: $0, msg: message) } ?? LedgerError(file: file, line: line, msg: message)
        func m(_ pattern: String) -> [String]? { groups(pattern, message) }

        if let g = m(#"Invalid reference to unknown account '(.+)'"#) {
            e.msg = Said.notOpened(g[0]); e.accountMisuse = true
        } else if let g = m(#"Invalid reference to inactive account '(.+)'"#) {
            let a = g[0], acc = L.accounts[a], date = entry?.date ?? ""
            if let o = acc?.open, date < o { e.msg = Said.notOpenUntil(a, o) }
            else if let c = acc?.close { e.msg = Said.closed(a, c) }
            else { e.msg = Said.notOpened(a) }
            e.accountMisuse = true
        } else if let g = m(#"Invalid currency (\S+) for account '(.+)'"#) {
            e.msg = Said.notAllowed(g[1], g[0]); e.accountMisuse = true
        } else if let g = m(#"Duplicate open directive for (.+)"#) {
            e.msg = Said.openedTwice(g[0])
        } else if let g = m(#"Unopened account (.+) is being closed"#) {
            e.msg = Said.closingUnopened(g[0])
        } else if let g = m(#"Transaction does not balance: \((.+)\)"#) {
            e.msg = Said.unbalanced(g[0])
        } else if let g = m(#"Balance failed for '(.+)': expected (\S+) (\S+) != accumulated (\S+) \S+ \((\S+) too (much|little)\)"#) {
            let diff = (Double(g[4]) ?? 0) * (g[5] == "much" ? 1 : -1)
            e.msg = Said.balanceFailed(g[0], expected: "\(fmtNum(Double(g[1]))) \(g[2])", got: fmtNum(Double(g[3])), diff: fmtNum(diff))
            e.balanceFailed = true
        } else if m("Unused Pad entry") != nil, let pad = entry {
            e.msg = Said.padUnused(pad.account ?? "")
        } else if let g = m(#"Missing Commodity directive for '(.+?)' in '.*'"#) {
            // on the first entry that uses it, where 添加 commodity puts it right
            let c = g[0]
            e = firstUse[c].map { LedgerError(entry: $0, msg: Said.missingCommodity(c)) } ?? LedgerError(file: nil, line: nil, msg: Said.missingCommodity(c))
            e.fix = .declareCommodity(c)
        } else if message.hasPrefix("Duplicate entry"), let x = entry, let o = repeats[ObjectIdentifier(x)] {
            e.msg = Said.duplicate(of: o)
        } else if let g = m(#"Non-leaf account '(.+)' has postings on it"#) {
            e.msg = Said.leafOnly(g[0])
        } else if let g = m(#"Document root '(.+)' does not exist"#) {
            // a folder outside the repository, or none could be listed: what the app cannot do, not a fault
            let d = g[0], inRepo = repoPath(d) != d
            e = inRepo && listed ? LedgerError(file: root, line: 0, msg: Said.documentFolderMissing(repoPath(d)))
                : LedgerError(file: root, line: 0, msg: inRepo ? Said.documentsUnlisted() : Said.documentsAbsolute(d))
            e.soft = !(inRepo && listed)
        } else if let g = m(#"Invalid date on document file '(.+)'"#) {
            e.msg = Said.documentDate(g[0])
        } else if let g = m(#"File does not exist: "(.+)""#) {
            e.msg = Said.documentMissing(repoPath(g[0]))
        } else if let g = m(#"Negative prices are not allowed: (\S+ \S+) \(.*"#) {
            e.msg = Said.negativePrice(g[0])
        } else if let g = m(#"(No position matches|Ambiguous matches for|Not enough lots to reduce) "(.+)"(?: against balance)?"#) {
            let a = g[1], p = entry.flatMap { lotPosting($0, a) }
            let c = p?.currency ?? "", spec = p?.cost?.raw ?? ""
            switch g[0] {
            case "No position matches": e.msg = Said.noLot(a, c, spec)
            case "Ambiguous matches for": e.msg = Said.ambiguous(a, c, spec)
            default: e.msg = Said.notEnough(a, c)
            }
        } else if let g = m(#"File glob "(.+)" does not match any files"#) {
            // a wildcard can't be expanded without the repository's file list: what the app cannot do
            let inc = g[0], wild = inc.contains { "*?[".contains($0) }
            e.msg = wild && !listed ? Said.includeUnexpanded(inc) : Said.includeNoMatch(inc)
            e.soft = wild && !listed
        } else if let g = m(#"Error importing "(.+)": adzuki runs no Python plugins"#) {
            // listed under the ledger's plugins as not run; bean-check on a computer runs it
            e.msg = Said.pythonPlugin(g[0]); e.soft = true
        } else if let g = m(#"Invalid token: '(.*)'"#) {
            e.msg = Said.unrecognized(g[0])
        }
        return e
    }

    /// the posting at cost on `account`, as written in the transaction (one Beancount could not book has none)
    private func lotPosting(_ t: Entry, _ account: String) -> Posting? {
        for line in t.src.components(separatedBy: "\n") where line.contains("{") {
            let s = line.trimmingCharacters(in: .whitespaces)
            guard s.hasPrefix(account + " ") || s.dropFirst(2).hasPrefix(account + " ") else { continue }
            if let p = parsePosting(trimEnd(stripComment(Array(line.unicodeScalars)))), p.account == account { return p }
        }
        return nil
    }
}

/// the groups of `pattern` when it matches the whole of `text`
private func groups(_ pattern: String, _ text: String) -> [String]? {
    guard let re = try? NSRegularExpression(pattern: "^(?:" + pattern + ")$", options: [.dotMatchesLineSeparators]) else { return nil }
    let ns = text as NSString
    guard let r = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
    return (1..<r.numberOfRanges).map { r.range(at: $0).location == NSNotFound ? "" : ns.substring(with: r.range(at: $0)) }
}
