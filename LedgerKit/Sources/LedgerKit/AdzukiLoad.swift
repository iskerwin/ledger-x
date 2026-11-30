// The ledger read by adzuki (Beancount's rules in Rust) as LedgerKit's `Ledger`. The one file that imports Adzuki:
// its Swift declares `Ledger`, `Posting`, `LedgerError` and others, so here LedgerKit's own types are the unqualified
// names and adzuki's are written `Adzuki.…`.
import Foundation
import Adzuki

/// the adzuki release this LedgerKit is built with (`Adzuki.version()`)
public func adzukiVersion() -> String { Adzuki.version() }

/// adzuki's full load of `root` (a repository path) from these files, and the texts it read
func adzukiRead(root: String, paths: Set<String>?, read: @escaping (String) throws -> String) -> (Adzuki.Ledger, [String: String]) {
    let repo = Repo(paths: paths, read: read)
    let l = Adzuki.loadLedger(root: Repo.base + root, source: repo)
    return (l, repo.texts)
}

/// The ledger as adzuki reads, books and checks it, as LedgerKit's `Ledger`: what `loadLedger(root:listFiles:readFile:)`
/// gives, with Beancount's rules. Entries keep the text as written (`src`, lines, how a cost or price was written),
/// so editing works on them as on LedgerKit's own; their order is LedgerKit's (date, kind, then as read).
public func loadLedgerAdzuki(root: String = "main.bean", listFiles: (() -> [String])? = nil, readFile: @escaping (String) throws -> String) -> Ledger {
    let (l, texts) = adzukiRead(root: root, paths: listFiles.map { Set($0()) }, read: readFile)
    var a = AdzukiAssembly(l, root: root, texts: texts, listed: listFiles != nil)
    return a.ledger()
}

/// The ledger kept loaded by adzuki between loads (`Adzuki.LedgerDb`): a load passes each file it read last time
/// whose text has changed, and adzuki re-reads only those and re-books from the first entry that differs. Each load
/// gives what `loadLedgerAdzuki` gives for the same files. For one state of the ledger at a time (the files with the
/// queue applied): a load with other files or another root starts again from a full load.
public final class LedgerSession: @unchecked Sendable {
    private let lock = NSLock()
    private var db: Adzuki.LedgerDb?
    private var root = "", paths: Set<String> = []
    /// what the files read as at the last load, by repository path
    private var given: [String: String] = [:]
    private var repo: Repo?
    private var kept = KeptEntries()
    /// the reader of the load running: the Db reads a file it hasn't read before through it
    private var reader: (String) throws -> String = { _ in throw Adzuki.SourceError.NotFound }

    /// the last load's time in seconds: reading the files to find the changed ones, adzuki (its reload and the
    /// packed result read into Swift), and building LedgerKit's `Ledger` from it
    public private(set) var lastTimes: (read: Double, adzuki: Double, assembly: Double) = (0, 0, 0)
    /// the assembly's stages in the last load, in seconds
    public private(set) var lastStages: [(String, Double)] = []

    public init() {}

    /// Forget the kept ledger: the next load is a full one.
    public func reset() { lock.withLock { db = nil; repo = nil; given = [:]; kept = KeptEntries() } }

    public func load(root: String = "main.bean", listFiles: () -> [String], readFile: @escaping (String) throws -> String) -> Ledger {
        lock.lock(); defer { lock.unlock() }
        reader = readFile
        let paths = Set(listFiles())
        let t0 = ContinuousClock.now
        let db: Adzuki.LedgerDb, repo: Repo
        var changed: Set<String> = []
        if let d = self.db, let r = self.repo, !r.missed, root == self.root, paths == self.paths, let c = pass(to: d, readFile) {
            (db, repo, changed) = (d, r, c)
        } else {
            (db, repo) = start(root: root, paths: paths)
        }
        let before = Set(given.keys)
        let t1 = ContinuousClock.now
        let l = db.loadLedger()
        let t2 = ContinuousClock.now
        given = repo.texts.merging(given) { _, set in set }
        // a file read for the first time is not among them: nothing is kept for it
        var a = AdzukiAssembly(l, root: root, texts: given, listed: true, kept: kept, unchanged: before.subtracting(changed))
        let L = a.ledger()
        lastStages = Array(zip(a.stages.names, a.stages.seconds))
        let seconds = { (d: Duration) in Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }
        lastTimes = (seconds(t1 - t0), seconds(t2 - t1), seconds(ContinuousClock.now - t2))
        return L
    }

    /// gives the Db each file that reads differently now, and returns them; nil when one can't be read any more
    private func pass(to db: Adzuki.LedgerDb, _ read: (String) throws -> String) -> Set<String>? {
        var changed: Set<String> = []
        for (path, old) in given {
            guard let text = try? read(path) else { return nil }
            if text != old { db.setFile(path: Repo.base + path, text: text); given[path] = text; changed.insert(path) }
        }
        return changed
    }

    private func start(root: String, paths: Set<String>) -> (Adzuki.LedgerDb, Repo) {
        let r = Repo(paths: paths) { [unowned self] in try self.reader($0) }
        let d = Adzuki.LedgerDb(root: Repo.base + root, source: r)
        (db, repo, self.root, self.paths, given, kept) = (d, r, root, paths, [:], KeptEntries())
        return (d, r)
    }
}

/// a repository path from one of adzuki's ("/ledger/a.bean" → "a.bean")
func repoPath(_ p: String) -> String { p.hasPrefix(Repo.base) ? String(p.dropFirst(Repo.base.count)) : p }

/// how many decimal places a number is written with ("1.50" → 2)
private func places(_ n: String) -> Int {
    var seen = false, count = 0
    for b in n.utf8 {
        if seen { if b >= 48 && b <= 57 { count += 1 } else { break } } else if b == 46 { seen = true }
    }
    return count
}

/// one file's text as bytes, for the slices adzuki points at
private final class SourceBytes {
    let bytes: [UInt8]
    private var starts: [Int]?
    init(_ text: String) { bytes = Array(text.utf8) }

    /// the text between two byte offsets, without the newline that ends it
    func slice(_ from: Int, _ to: Int) -> String {
        var e = min(to, bytes.count)
        while e > from && (bytes[e - 1] == 10 || bytes[e - 1] == 13) { e -= 1 }
        return String(decoding: bytes[from..<e], as: UTF8.self)
    }

    /// line `n` (1-based)
    func line(_ n: Int) -> String {
        if starts == nil {
            var s = [0]
            for (i, b) in bytes.enumerated() where b == 10 { s.append(i + 1) }
            starts = s
        }
        guard let s = starts, n >= 1, n <= s.count else { return "" }
        return slice(s[n - 1], n < s.count ? s[n] : bytes.count)
    }
}

/// Each file's entries as the last assembly converted them, in the order adzuki gave them: the directive, the entry
/// made from it (never handed out: each load gets its own copy) and the lots its postings were booked against.
/// An entry of a file whose text is as it was, from a directive equal to the one kept, is copied, not converted again.
final class KeptEntries {
    struct Item {
        let directive: Adzuki.Directive
        let entry: Entry
        let lots: [Int: [(units: Double, cost: LotCost)]]
    }
    var byFile: [String: [Item]] = [:]
}

/// seconds spent in each stage of the last assembly, for measuring
struct AssemblyStages {
    var names: [String] = [], seconds: [Double] = []
    private var last = ContinuousClock.now
    mutating func mark(_ name: String) {
        let now = ContinuousClock.now, d = now - last
        names.append(name); seconds.append(Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18)
        last = now
    }
}

private struct AdzukiAssembly {
    var stages = AssemblyStages()
    /// the last assembly's entries, and the files whose text has not changed since it
    let kept: KeptEntries?
    let unchanged: Set<String>
    let l: Adzuki.Ledger
    let root: String
    let sources: [String: SourceBytes]
    let fileOrder: [String: Int]
    /// the lots each posting with a cost holds, one per lot it was booked against
    var lots: [ObjectIdentifier: [(units: Double, cost: LotCost)]] = [:]

    /// the repository's files were listed
    let listed: Bool
    /// each of adzuki's file names as a repository path, worked out once
    var paths: [String: String] = [:]
    mutating func path(_ f: String) -> String {
        if let p = paths[f] { return p }
        let p = repoPath(f); paths[f] = p; return p
    }

    init(_ l: Adzuki.Ledger, root: String, texts: [String: String], listed: Bool, kept: KeptEntries? = nil, unchanged: Set<String> = []) {
        self.listed = listed
        self.kept = kept; self.unchanged = unchanged
        self.l = l; self.root = root
        stages = AssemblyStages()
        sources = texts.mapValues(SourceBytes.init)
        stages.mark("bytes")
        var order: [String: Int] = [:]
        for (i, f) in l.files.enumerated() { order[repoPath(f)] = i }
        fileOrder = order
    }

    mutating func ledger() -> Ledger {
        let L = Ledger()
        L.files = l.files.map(repoPath)
        (L.options, L.plugins) = Self.options(l.options)
        if let b = L.options["operating_currency"]?.first, let bb = b { L.base = bb }

        // the transaction a pad makes has the pad's text
        func key(_ s: Adzuki.SourceRange) -> String { "\(s.file)|\(s.start)" }
        let pads = Set(l.directives.compactMap { d -> String? in
            if case .pad = d.kind, let s = d.source { return key(s) }
            return nil
        })
        var padAt: [String: Entry] = [:]
        var padding: [(Entry, String)] = []
        var parsed: [(Entry, Int)] = []   // with the order it was read in
        var made: [Entry] = []            // a plugin's: after everything read
        var implicit: [String: [Entry]] = [:]   // by the transaction they come from
        // balance assertions that did not hold, by entry: a plugin's (check_closing) has no place to key them by
        var failed = Set<ObjectIdentifier>()
        var nth: [String: Int] = [:]
        var keep: [String: [KeptEntries.Item]] = [:]
        for d in l.directives {
            guard let e = keptOrNew(d, &nth, &keep) else { continue }
            if case .balance(_, _, _, let diff) = d.kind, diff != nil { failed.insert(ObjectIdentifier(e)) }
            // implicit_prices: given its transaction's place and text
            if e.type == .price, e.meta["__implicit_prices__"] != nil {
                e.synthetic = true; e.src = ""; implicit["\(e.file)|\(e.line)", default: []].append(e)
            } else if let s = d.source {
                if case .pad = d.kind { padAt[key(s)] = e }
                if case .transaction = d.kind, pads.contains(key(s)) {
                    e.synthetic = true; e.meta = Meta()
                    padding.append((e, key(s))); continue
                }
                parsed.append((e, (fileOrder[path(s.file)] ?? 0) << 32 | Int(s.start)))
            } else {
                e.synthetic = true; made.append(e)
            }
        }
        if let kept { kept.byFile = keep }
        stages.mark("entries")
        for (t, k) in padding { if let pad = padAt[k] { t.file = pad.file; t.line = pad.line; t.startLine = pad.startLine; t.endLine = pad.endLine; t.src = pad.src } }
        let input = parsed.sorted { $0.1 < $1.1 }.map { $0.0 } + made
        for (i, e) in input.enumerated() { e.seq = i }
        L.entries = input.sorted { a, b in
            if a.date != b.date { return a.date < b.date }
            let oa = typeOrder(a.type), ob = typeOrder(b.type)
            if oa != ob { return oa < ob }
            return a.seq < b.seq
        }

        let defaultBooking = ((L.options["booking_method"]?.first ?? nil) ?? "STRICT").uppercased()
        for e in L.entries {
            switch e.type {
            case .open:
                let a = e.account ?? ""
                L.accounts[a] = Account(name: a, open: e.date, close: nil, currencies: e.currencies, booking: e.booking, meta: e.meta)
            case .close: if let a = e.account, L.accounts[a] != nil { L.accounts[a]!.close = e.date }
            case .commodity: if let c = e.currency { L.commodities[c] = e.meta }
            case .price: L.prices.append(e)
            case .event: L.events.append(e)
            case .note: L.notes.append(e)
            case .document: L.documents.append(e)
            case .pad: L.pads.append(e)
            case .balance: L.balances.append(e)
            case .txn:
                L.txns.append(e)
                // implicit_prices: the prices it makes, right after their transaction
                if !implicit.isEmpty, let made = implicit["\(e.file)|\(e.line)"] { for x in made { x.startLine = e.startLine; x.endLine = e.endLine; L.prices.append(x) } }
            default: break
            }
        }
        if !padding.isEmpty {
            L.txns = (L.txns + padding.map { $0.0 }).enumerated().sorted { a, b in
                let x = a.element, y = b.element
                if x.date != y.date { return x.date < y.date }
                let sx = x.synthetic ? Int.max : x.seq, sy = y.synthetic ? Int.max : y.seq
                if sx != sy { return sx < sy }
                return a.offset < b.offset
            }.map { $0.element }
        }
        for (i, t) in L.txns.enumerated() { t.id = i }
        for t in L.txns { for p in t.postings where L.accounts[p.account] == nil { L.accounts[p.account] = Account(name: p.account, implicit: true) } }
        stages.mark("order")

        // running balances and lots, in the order LedgerKit books: each day's balances before its transactions
        var bal: [String: [String: Double]] = [:]
        var inv: [String: [Lot]] = [:]
        func subtotal(_ acct: String, _ c: String) -> Double {
            var s = 0.0
            let prefix = acct + ":"
            for (a, cs) in bal where a == acct || a.hasPrefix(prefix) { if let v = cs[c] { s += v } }
            return s
        }
        // each day's balances first, as typeOrder; otherwise in the order they are in
        let steps: [(Entry, Int)] = L.txns.map { ($0, 0) } + L.balances.map { ($0, 1) }
        let events: [(Entry, Int)] = steps.enumerated().sorted { (a: (offset: Int, element: (Entry, Int)), b: (offset: Int, element: (Entry, Int))) -> Bool in
            let x = a.element.0, y = b.element.0
            if x.date != y.date { return x.date < y.date }
            if a.element.1 != b.element.1 { return a.element.1 > b.element.1 }
            return a.offset < b.offset
        }.map { $0.element }
        for (e, kind) in events {
            if kind == 1 {
                let acct = e.account ?? "", ccy = e.currency ?? ""
                let got = subtotal(acct, ccy)
                let ok = !failed.contains(ObjectIdentifier(e))
                L.balanceResults.append(BalanceResult(entry: e, got: got, ok: ok, diff: got - e.number))
                continue
            }
            let method = { (a: String) in (L.accounts[a]?.booking ?? defaultBooking).uppercased() }
            for p in e.postings {
                guard let u = p.units, let c = p.currency else { continue }
                bal[p.account, default: [:]][c, default: 0] += u
                // taken out and put back, so the array is changed in place rather than copied for each posting
                var held = inv.removeValue(forKey: p.account) ?? []
                func same(_ x: Lot, _ lc: LotCost?) -> Bool { x.currency == c && x.cost == lc }
                if let parts = lots[ObjectIdentifier(p)] {
                    let reducing = method(p.account) != "NONE" && held.contains { $0.currency == c && $0.cost != nil && sign($0.units) == -sign(u) }
                    var booked: [Booked] = []
                    for part in parts {
                        if let hit = held.first(where: { same($0, part.cost) }) {
                            hit.units += part.units
                            if reducing { booked.append(Booked(lot: hit, take: abs(part.units))) }
                        } else {
                            held.append(Lot(units: part.units, currency: c, cost: part.cost))
                        }
                    }
                    if reducing {
                        p.booked = booked
                        held.removeAll { abs($0.units) < 1e-9 }
                    } else {
                        p.augment = true
                        // a lot bought with no number in its braces: its cost was worked out
                        if let c = p.cost, c.perUnit == nil, c.total == nil, c.currency != nil { c.interpolated = true }
                    }
                } else if let hit = held.first(where: { same($0, nil) }) {
                    hit.units += u
                } else {
                    held.append(Lot(units: u, currency: c, cost: nil))
                }
                inv[p.account] = held
            }
        }
        L.final = bal
        L.inventory = inv
        stages.mark("book")

        // errors where they are, linked to the entry that starts on that line
        struct Place: Hashable { let file: String, line: Int }
        var at: [Place: Entry] = [:]
        if !l.errors.isEmpty { for e in L.entries + L.txns { let k = Place(file: e.file, line: e.line); if at[k] == nil { at[k] = e } } }
        let words = AdzukiErrors(L, root: root, listed: listed)
        L.errors = l.errors.map { x in
            // `<check_commodity>`, `<load>` and the like name no file
            let file = x.file.hasPrefix("<") ? nil : repoPath(x.file)
            let line = x.line == 0 ? nil : Int(x.line)
            let entry = file.flatMap { f in line.flatMap { at[Place(file: f, line: $0)] } }
            return words.error(message: x.message, file: file, line: line, entry: entry)
        }
        stages.mark("errors")
        buildRates(L)
        stages.mark("rates")
        return L
    }

    /// Beancount's options as LedgerKit keeps them (each value as written), and its plugins
    static func options(_ all: [Adzuki.OptionEntry]) -> ([String: [String?]], [(String?, String?)]) {
        func text(_ v: Adzuki.OptionValue) -> String? {
            switch v {
            case .null: return nil
            case .bool(let b): return b ? "TRUE" : "FALSE"
            case .int(let i): return String(i)
            case .str(let s): return s
            case .number(let n): return n
            case .list(let items): return items.compactMap(text).joined(separator: ",")
            case .pairs(let items): return items.map { "\($0.key):\(text($0.value) ?? "")" }.joined(separator: ",")
            }
        }
        var out: [String: [String?]] = [:]
        var plugins: [(String?, String?)] = []
        for o in all {
            switch (o.name, o.value) {
            case ("plugin", .list(let items)):
                for case .list(let pair) in items { plugins.append((pair.first.flatMap(text), pair.count > 1 ? text(pair[1]) : nil)) }
            case (_, .list(let items)): out[o.name] = items.map(text)
            case (_, .pairs(let items)): out[o.name] = items.map { "\($0.key):\(text($0.value) ?? "")" }
            default: out[o.name] = [text(o.value)]
            }
        }
        return (out, plugins)
    }

    static func meta(_ m: [Adzuki.MetaEntry]?) -> (Meta, automatic: Bool) {
        guard let m, !m.isEmpty else { return (Meta(), false) }
        var out = Meta(), automatic = false
        for x in m {
            if x.key == "__automatic__" { automatic = true; continue }
            if x.key.hasPrefix("__") && x.key != "__implicit_prices__" { continue }
            switch x.value {
            case .str(let s): out[x.key] = .string(s)
            case .account(let a): out[x.key] = .raw(a)
            case .number(let n): out[x.key] = .number(Double(n) ?? 0)
            case .date(let d): out[x.key] = .date(d)
            case .bool(let b): out[x.key] = .bool(b)
            case .amount(let a): if let n = a.number, let c = a.currency { out[x.key] = .amount(Double(n) ?? 0, c) }
            case .null, .tolerances: break
            }
        }
        return (out, automatic)
    }

    mutating func source(_ s: Adzuki.SourceRange) -> SourceBytes? { sources[path(s.file)] }

    /// `d` as an entry: a copy of the one kept for it when the directive is the same (the `n`th of its file, as last
    /// time) and so is its text (the whole file unchanged, or in a changed file the entry's own text), otherwise
    /// converted, and kept for the next load. What the conversion reads is the directive and its text only.
    mutating func keptOrNew(_ d: Adzuki.Directive, _ nth: inout [String: Int], _ keep: inout [String: [KeptEntries.Item]]) -> Entry? {
        guard let kept, let s = d.source else { return entry(d) }
        let f = path(s.file)
        let n = nth[f, default: 0]
        nth[f] = n + 1
        if let items = kept.byFile[f], n < items.count, items[n].directive == d,
           unchanged.contains(f) || source(s)?.slice(Int(s.start), Int(s.end)) == items[n].entry.src {
            let item = items[n]
            keep[f, default: []].append(item)
            let e = item.entry.copy()
            for (i, parts) in item.lots { lots[ObjectIdentifier(e.postings[i])] = parts }
            return e
        }
        guard let e = entry(d) else { return nil }
        var held: [Int: [(units: Double, cost: LotCost)]] = [:]
        for (i, p) in e.postings.enumerated() { if let parts = lots[ObjectIdentifier(p)] { held[i] = parts } }
        keep[f, default: []].append(KeptEntries.Item(directive: d, entry: e.copy(), lots: held))
        return e
    }

    mutating func entry(_ d: Adzuki.Directive) -> Entry? {
        let type: EntryType
        switch d.kind {
        case .open: type = .open
        case .close: type = .close
        case .commodity: type = .commodity
        case .pad: type = .pad
        case .balance: type = .balance
        case .transaction: type = .txn
        case .note: type = .note
        case .event: type = .event
        case .query: type = .query
        case .price: type = .price
        case .document: type = .document
        case .custom: type = .custom
        }
        let e: Entry
        var text = ""
        if let s = d.source {
            e = Entry(type: type, date: d.date, file: path(s.file), line: Int(s.firstLine), startLine: Int(s.firstLine) - 1, endLine: Int(s.lastLine) - 1)
            text = source(s)?.slice(Int(s.start), Int(s.end)) ?? ""
            e.src = text
        } else if case .document = d.kind {
            e = Entry(type: type, date: d.date, file: root, line: 0, startLine: -1, endLine: -1)
        } else {
            e = Entry(type: type, date: d.date, file: repoPath(d.file), line: Int(d.line), startLine: Int(d.line) - 1, endLine: Int(d.line) - 1)
        }
        e.meta = Self.meta(d.meta).0
        switch d.kind {
        case let .open(account, currencies, booking):
            e.account = account; e.currencies = currencies ?? []; e.booking = booking
        case let .close(account): e.account = account
        case let .commodity(currency): e.currency = currency
        case let .pad(account, sourceAccount): e.account = account; e.source = sourceAccount
        case let .balance(account, amount, tolerance, _):
            e.account = account; e.currency = amount.currency
            e.number = Double(amount.number ?? "") ?? 0; e.digits = places(amount.number ?? "")
            e.tolerance = tolerance.flatMap(Double.init)
        case let .price(currency, amount):
            e.currency = currency; e.number = Double(amount.number ?? "") ?? 0; e.quote = amount.currency
        case let .transaction(flag, payee, narration, tags, links, postings):
            e.flag = flag; e.payee = payee ?? ""; e.hasPayee = payee != nil; e.narration = narration
            e.tags = Self.written(tags, "#", text); e.links = Self.written(links, "^", text)
            var bytes: SourceBytes?
            if let s = d.source { bytes = source(s) }
            e.postings = self.postings(postings, bytes)
        case let .event(kind, description): e.name = kind; e.eventDescription = description
        case let .query(name, queryString): e.name = name; e.query = queryString
        case let .note(account, comment, _, _): e.account = account; e.comment = comment
        case let .document(account, filename, tags, links):
            e.account = account; e.tags = tags; e.links = links
            if d.source != nil, let x = parseFile(text, file: e.file).entries.first, x.type == .document {
                e.path = x.path; e.tags = x.tags; e.links = x.links
            } else {
                // found in a documents folder: the path from main.bean's folder, as LedgerKit gives it
                let base = root.range(of: "/", options: .backwards).map { String(root[..<$0.upperBound]) } ?? ""
                let rel = repoPath(filename)
                e.path = rel.hasPrefix(base) ? String(rel.dropFirst(base.count)) : rel
            }
        case .custom:
            if let x = parseFile(text, file: e.file).entries.first, x.type == .custom { e.name = x.name; e.values = x.values }
        }
        return e
    }

    /// tags or links in the order they are written, those not written there (pushtag) first
    static func written(_ items: [String], _ mark: String, _ text: String) -> [String] {
        if items.count < 2 { return items }
        let pos = items.map { t -> Int in
            guard let r = text.range(of: mark + t) else { return -1 }
            return text.distance(from: text.startIndex, to: r.lowerBound)
        }
        return zip(items, pos).enumerated().sorted { a, b in
            a.element.1 != b.element.1 ? a.element.1 < b.element.1 : a.offset < b.offset
        }.map { $0.element.0 }
    }

    /// adzuki's booked postings as LedgerKit's: the lots one reduction took become that one posting again, with the
    /// average cost; a posting with a cost or price keeps how it was written, from its line
    mutating func postings(_ ps: [Adzuki.Posting], _ text: SourceBytes?) -> [Posting] {
        var out: [(UInt32, Posting)] = []
        var last: (line: UInt32, posting: Posting)?
        for a in ps {
            let (meta, automatic) = Self.meta(a.meta)
            let units = a.units?.number.flatMap(Double.init)
            // another lot of the reduction just before it
            if !automatic, a.line != 0, let prev = last, prev.line == a.line, prev.posting.account == a.account,
               case let .cost(number, currency, date, label)? = a.cost, var parts = lots[ObjectIdentifier(prev.posting)],
               let u = units, prev.posting.currency == a.units?.currency {
                parts.append((u, LotCost(number: Double(number) ?? 0, currency: currency, date: date, label: label)))
                lots[ObjectIdentifier(prev.posting)] = parts
                let p = prev.posting
                p.units = (p.units ?? 0) + u
                let held = parts.reduce(0.0) { $0 + $1.units }
                p.cost?.number = held != 0 ? parts.reduce(0.0) { $0 + $1.units * $1.cost.number } / held : 0
                continue
            }
            let p = Posting(account: a.account)
            p.flag = a.flag
            p.units = units; p.currency = a.units?.currency
            p.digits = a.units?.number.map(places)
            p.meta = meta
            p.interpolated = automatic
            var written: Posting?
            if a.line != 0, let t = text, a.cost != nil || a.price != nil {
                let s = t.line(Int(a.line))
                if s.contains("{") || s.contains("@") { written = parsePosting(trimEnd(stripComment(Array(s.unicodeScalars)))) }
            }
            // Beancount marks a posting whose cost or price it worked out as automatic too; LedgerKit only one whose
            // units it filled in
            if let w = written, w.units != nil { p.interpolated = false; p.digits = w.digits }
            switch a.cost {
            case let .cost(number, currency, date, label)?:
                let c = written?.cost ?? CostSpec(totalBraces: false, raw: "")
                c.number = Double(number); c.currency = currency; c.date = date; c.label = label
                p.cost = c
                if let u = units { lots[ObjectIdentifier(p)] = [(u, LotCost(number: Double(number) ?? 0, currency: currency, date: date, label: label))] }
            case let .spec(numberPer, _, _, currency, date, label, merge)?:
                let c = written?.cost ?? CostSpec(totalBraces: false, raw: "")
                c.number = numberPer.flatMap(Double.init); c.currency = c.currency ?? currency
                c.date = c.date ?? date; c.label = c.label ?? label; c.merge = c.merge || merge
                p.cost = c
            case nil: break
            }
            if let pr = a.price {
                let x = written?.price ?? PriceSpec(number: nil, currency: nil, total: false, raw: nil)
                x.currency = pr.currency
                if x.number == nil { x.number = pr.number.flatMap(Double.init) }
                if x.raw == nil {
                    x.interpolated = true
                    x.raw = x.total ? x.number.flatMap { n in units.map { abs($0) * n } } : x.number
                }
                p.price = x
            }
            out.append((a.line, p))
            last = (a.line, p)
        }
        // as written: Beancount's booking groups them by currency
        if zip(out, out.dropFirst()).allSatisfy({ $0.0 != 0 && $0.0 <= $1.0 }) { return out.map { $0.1 } }
        return out.enumerated().sorted { x, y in
            let lx = x.element.0 == 0 ? UInt32.max : x.element.0, ly = y.element.0 == 0 ? UInt32.max : y.element.0
            return lx != ly ? lx < ly : x.offset < y.offset
        }.map { $0.element.1 }
    }
}


/// The repository's files for adzuki, under `Repo.base`: `read` gives a file's text, `paths` are all of them (for
/// include globs, `exists` and the documents folders); without them a path exists when it can be read.
final class Repo: Adzuki.FileSource, @unchecked Sendable {
    /// the repository as adzuki sees it: an absolute root, as Beancount makes every path absolute
    static let base = "/ledger/"
    let paths: Set<String>?
    let dirs: Set<String>
    private let readText: (String) throws -> String
    private let lock = NSLock()
    private var kept: [String: String] = [:]

    init(paths: Set<String>?, read: @escaping (String) throws -> String) {
        self.paths = paths
        var dirs: Set<String> = [""]
        for p in paths ?? [] {
            var parts = p.split(separator: "/").dropLast()
            while !parts.isEmpty { dirs.insert(parts.joined(separator: "/")); parts.removeLast() }
        }
        self.dirs = dirs
        readText = read
    }

    /// a file listed could not be read (not downloaded yet, say): a ledger kept loaded must read it again
    private(set) var missed = false

    /// the texts read so far, by repository path
    var texts: [String: String] { lock.lock(); defer { lock.unlock() }; return kept }

    /// a path under the root, as a repository path ("" for the root); nil outside it
    private func inside(_ path: String) -> String? {
        guard path.hasPrefix(Repo.base) || path + "/" == Repo.base else { return nil }
        var out: [Substring] = []
        for part in path.dropFirst(Repo.base.count).split(separator: "/") {
            if part == "." { continue }
            if part == ".." { if out.isEmpty { return nil }; out.removeLast() } else { out.append(part) }
        }
        return out.joined(separator: "/")
    }

    private func outside(_ p: String) -> String { p.isEmpty ? String(Repo.base.dropLast()) : Repo.base + p }

    func read(path: String) throws -> String {
        guard let p = inside(path), paths?.contains(p) ?? true else { throw Adzuki.SourceError.NotFound }
        if let t = texts[p] { return t }
        let text: String
        do { text = try readText(p) } catch {
            lock.withLock { missed = true }
            throw Adzuki.SourceError.Other(message: error.localizedDescription)
        }
        lock.lock(); kept[p] = text; lock.unlock()
        return text
    }

    func glob(pattern: String) throws -> [String] {
        guard let p = inside(pattern) else { return [] }
        // Beancount globs every include, a plain path too: without a file list, a plain path is there when it reads
        guard let paths else { return p.contains(where: { "*?[".contains($0) }) || !exists(path: pattern) ? [] : [pattern] }
        // as Beancount's glob (Python's, recursive): `*` stops at a slash, `**/` is any number of folders, none too;
        // a name that starts with a dot only by a pattern part that does
        let parts = p.split(separator: "/", omittingEmptySubsequences: false)
        return paths.filter { path in
            globMatch(p, path) && !zip(path.split(separator: "/"), parts + Array(repeating: "", count: 64)).contains { name, part in
                name.hasPrefix(".") && !part.hasPrefix(".")
            }
        }.sorted().map(outside)
    }

    func exists(path: String) -> Bool {
        guard let p = inside(path) else { return false }
        guard let paths else { return (try? read(path: path)) != nil }
        return paths.contains(p) || dirs.contains(p)
    }

    func walk(top: String) throws -> [Adzuki.WalkDir] {
        guard let t = inside(top), dirs.contains(t) else { return [] }
        func children(_ d: String) -> (dirs: [String], files: [String]) {
            let pre = d.isEmpty ? "" : d + "/"
            let under = { (s: String) in s.hasPrefix(pre) && s.count > pre.count && !s.dropFirst(pre.count).contains("/") }
            return (dirs.filter(under).map { String($0.dropFirst(pre.count)) }.sorted(),
                    (paths ?? []).filter(under).map { String($0.dropFirst(pre.count)) }.sorted())
        }
        var out: [Adzuki.WalkDir] = []
        // top-down, as os.walk: a folder, then each of its folders in name order
        func visit(_ d: String, as shown: String) {
            let c = children(d)
            out.append(Adzuki.WalkDir(root: shown, dirs: c.dirs, files: c.files))
            for name in c.dirs { visit(d.isEmpty ? name : d + "/" + name, as: shown + "/" + name) }
        }
        visit(t, as: top.hasSuffix("/") ? String(top.dropLast()) : top)
        return out
    }
}

extension Entry {
    /// a copy that shares nothing that can change: its postings, their costs and prices are copied too
    func copy() -> Entry {
        let e = Entry(type: type, date: date, file: file, line: line, startLine: startLine, endLine: endLine)
        e.meta = meta; e.src = src; e.seq = seq; e.id = id
        e.flag = flag; e.payee = payee; e.narration = narration; e.hasPayee = hasPayee; e.tags = tags; e.links = links
        e.postings = postings.map { $0.copy() }
        e.bad = bad; e.synthetic = synthetic
        e.account = account; e.currencies = currencies; e.booking = booking; e.currency = currency; e.number = number
        e.digits = digits; e.tolerance = tolerance; e.source = source; e.comment = comment; e.path = path; e.name = name
        e.eventDescription = eventDescription; e.query = query; e.quote = quote; e.values = values
        return e
    }
}

extension Posting {
    /// a copy with its own cost and price
    func copy() -> Posting {
        let p = shallowCopy()
        p.cost = cost?.copy()
        p.price = price.map { x in
            let c = PriceSpec(number: x.number, currency: x.currency, total: x.total, raw: x.raw)
            c.interpolated = x.interpolated
            return c
        }
        return p
    }
}
