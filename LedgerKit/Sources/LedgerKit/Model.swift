import Foundation

// Monetary calculations use Double with centralized rounding and formatting.
// Regression tests and Beancount report comparisons validate numerical behavior.

public let EPS = 1e-9

public enum MetaValue: Equatable {
    case string(String)
    case bool(Bool)
    case date(String)
    case number(Double)
    case amount(Double, String)
    case raw(String)

    public var display: String {
        switch self {
        case .string(let s): return s
        case .bool(let b): return b ? "TRUE" : "FALSE"
        case .date(let d): return d
        case .number(let n): return jsNumberString(n)
        case .amount(let n, let c): return jsNumberString(n) + " " + c
        case .raw(let s): return s
        }
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }
}

/// Ordered key/value metadata (insertion order is kept, later writes replace).
public struct Meta: Equatable {
    public private(set) var keys: [String] = []
    public private(set) var values: [String: MetaValue] = [:]
    public init() {}
    public subscript(key: String) -> MetaValue? {
        get { values[key] }
        set {
            if let v = newValue {
                if values[key] == nil { keys.append(key) }
                values[key] = v
            } else if values[key] != nil {
                values[key] = nil
                keys.removeAll { $0 == key }
            }
        }
    }
    public var isEmpty: Bool { keys.isEmpty }
    public var items: [(String, MetaValue)] { keys.map { ($0, values[$0]!) } }
}

public enum EntryType: String, Sendable {
    case txn, open, close, commodity, balance, pad, note, document, event, query, price, custom
}

public final class CostSpec: @unchecked Sendable {
    public var perUnit: Double?
    public var total: Double?
    public var currency: String?
    public var date: String?
    public var label: String?
    public var merge = false
    public var totalBraces: Bool
    public var raw: String
    public var number: Double?
    public var interpolated = false

    public init(totalBraces: Bool, raw: String) {
        self.totalBraces = totalBraces
        self.raw = raw
    }

    func copy() -> CostSpec {
        let c = CostSpec(totalBraces: totalBraces, raw: raw)
        c.perUnit = perUnit; c.total = total; c.currency = currency; c.date = date; c.label = label
        c.merge = merge; c.number = number; c.interpolated = interpolated
        return c
    }
}

public final class PriceSpec: @unchecked Sendable {
    public var number: Double?
    public var currency: String?
    public var total: Bool
    public var raw: Double?
    public var interpolated = false

    public init(number: Double?, currency: String?, total: Bool, raw: Double?) {
        self.number = number; self.currency = currency; self.total = total; self.raw = raw
    }
}

public struct LotCost: Equatable {
    public var number: Double
    public var currency: String?
    public var date: String?
    public var label: String?
}

public final class Lot: @unchecked Sendable {
    public var units: Double
    public var currency: String
    public var cost: LotCost?
    public init(units: Double, currency: String, cost: LotCost?) {
        self.units = units; self.currency = currency; self.cost = cost
    }
    func clone() -> Lot { Lot(units: units, currency: currency, cost: cost) }
}

public struct Booked {
    public let lot: Lot
    public let take: Double
}

public final class Posting: @unchecked Sendable {
    public var account: String
    public var flag: String?
    public var units: Double?
    public var currency: String?
    public var digits: Int?
    public var cost: CostSpec?
    public var price: PriceSpec?
    public var meta = Meta()
    public var interpolated = false
    public var booked: [Booked]?
    public var augment = false

    public init(account: String) { self.account = account }

    /// shallow copy, like `{ ...p }` in JS (cost / price objects are shared)
    func shallowCopy() -> Posting {
        let p = Posting(account: account)
        p.flag = flag; p.units = units; p.currency = currency; p.digits = digits
        p.cost = cost; p.price = price; p.meta = meta; p.interpolated = interpolated
        p.booked = booked; p.augment = augment
        return p
    }
}

public final class Entry: @unchecked Sendable, Identifiable {
    public let type: EntryType
    public var date: String
    public var file: String
    public var line: Int
    public var startLine: Int
    public var endLine: Int
    public var meta = Meta()
    public var src = ""
    public var seq = -1
    public var id = -1

    // transaction
    public var flag = "*"
    public var payee = ""
    public var narration = ""
    public var hasPayee = false
    public var tags: [String] = []
    public var links: [String] = []
    public var postings: [Posting] = []
    public var bad: [String] = []
    public var synthetic = false

    // other directives
    public var account: String?
    public var currencies: [String] = []
    public var booking: String?
    public var currency: String?
    public var number: Double = 0
    public var digits: Int = 0
    public var tolerance: Double?
    public var source: String?
    public var comment: String?
    public var path: String?
    public var name: String?
    public var eventDescription: String?
    public var query: String?
    public var quote: String?
    public var values: [MetaValue] = []

    public init(type: EntryType, date: String, file: String, line: Int, startLine: Int, endLine: Int) {
        self.type = type; self.date = date; self.file = file; self.line = line
        self.startLine = startLine; self.endLine = endLine
    }

    func copyBase(as type: EntryType) -> Entry {
        let e = Entry(type: type, date: date, file: file, line: line, startLine: startLine, endLine: endLine)
        e.meta = meta
        return e
    }
}

public struct LedgerError {
    public weak var entry: Entry?
    public var file: String?
    public var line: Int?
    public var msg: String
    public var soft = false
    /// what the app can do about it with one tap
    public var fix: LedgerFix?
    /// an account used outside its open line (not opened, not open yet, closed, another currency): bean-check
    /// rejects it whatever the reason, so the pre-save check offers no 仍然提交 for it
    public var accountMisuse = false
    /// a document whose file isn't in the repository: not something a change's check can judge, as a new
    /// attachment's file is written after the check
    public var missingFile = false
    /// a balance assertion that fails: the check before a save compares those by `balanceResults`
    public var failedAssertion = false

    public init(entry: Entry?, msg: String, soft: Bool = false) {
        self.entry = entry; self.file = entry?.file; self.line = entry?.line; self.msg = msg; self.soft = soft
    }
    public init(file: String?, line: Int?, msg: String) {
        self.entry = nil; self.file = file; self.line = line; self.msg = msg
    }
}

public struct Account {
    public var name: String
    public var open: String?
    public var close: String?
    public var currencies: [String] = []
    public var booking: String?
    public var meta = Meta()
    public var implicit = false
}

public struct BalanceResult {
    public let entry: Entry
    public let got: Double
    public let ok: Bool
    public let diff: Double
}

public struct RatePoint {
    public let date: String
    public let v: Double
}

/// Shared across threads once loaded (`@unchecked Sendable`): only LedgerKit, while building it, sets what it holds
public final class Ledger: @unchecked Sendable {
    public internal(set) var entries: [Entry] = []
    public internal(set) var files: [String] = []
    public internal(set) var options: [String: [String?]] = [:]
    public internal(set) var plugins: [(String?, String?)] = []
    public internal(set) var errors: [LedgerError] = []
    public internal(set) var accounts: [String: Account] = [:]
    public internal(set) var txns: [Entry] = []
    public internal(set) var balances: [Entry] = []
    public internal(set) var prices: [Entry] = []
    public internal(set) var commodities: [String: Meta] = [:]
    public internal(set) var pads: [Entry] = []
    public internal(set) var events: [Entry] = []
    public internal(set) var notes: [Entry] = []
    public internal(set) var documents: [Entry] = []
    public internal(set) var base = "CNY"
    public internal(set) var balanceResults: [BalanceResult] = []
    /// account -> currency -> units
    public internal(set) var final: [String: [String: Double]] = [:]
    public internal(set) var inventory: [String: [Lot]] = [:]
    public internal(set) var rates: [String: [RatePoint]] = [:]
    /// figures worked out from the ledger once and kept with it (it doesn't change once loaded)
    private var memo: [String: Any] = [:]
    private let memoLock = NSLock()

    public init() {}

    /// worked out the first time it's asked for, then kept: the key names everything the figure depends on besides
    /// the ledger (a period, today, a setting)
    public func memoized<T>(_ key: String, _ make: () -> T) -> T {
        memoLock.lock()
        if let v = memo[key] as? T { memoLock.unlock(); return v }
        memoLock.unlock()
        let v = make()
        memoLock.lock(); memo[key] = v; memoLock.unlock()
        return v
    }

    /// the last one `filtered(by:account:)` made, for the same filter again: one kept, as the text changes with each key
    private var lastFiltered: (key: String, ledger: Ledger)?

    /// the ledger as a filter shows it, as Fava's: only the transactions the search `text` finds (`TxQuery`) that
    /// touch `account` or one under it, everything else as it is. The ledger itself when the filter asks for nothing
    public func filtered(by text: String, account: String? = nil) -> Ledger {
        let query = TxQuery(text)
        if query.isEmpty && account == nil { return self }
        let key = (account ?? "") + "\n" + text
        memoLock.lock()
        if let last = lastFiltered, last.key == key { memoLock.unlock(); return last.ledger }
        memoLock.unlock()
        let under = (account ?? "") + ":"
        func touches(_ t: Entry) -> Bool {
            guard let account else { return true }
            return t.postings.contains { $0.account == account || $0.account.hasPrefix(under) }
        }
        let dropped = Set(txns.filter { !touches($0) || !query.matches($0, self) }.map(ObjectIdentifier.init))
        let out = Ledger()
        out.entries = entries.filter { !dropped.contains(ObjectIdentifier($0)) }
        out.files = files
        out.options = options
        out.plugins = plugins
        out.errors = errors
        out.accounts = accounts
        out.txns = txns.filter { !dropped.contains(ObjectIdentifier($0)) }
        out.balances = balances
        out.prices = prices
        out.commodities = commodities
        out.pads = pads
        out.events = events
        out.notes = notes
        out.documents = documents
        out.base = base
        out.balanceResults = balanceResults
        out.final = final
        out.inventory = inventory
        out.rates = rates
        memoLock.lock(); lastFiltered = (key, out); memoLock.unlock()
        return out
    }
}

// MARK: - JS number helpers

/// `String(n)` in JS for the values we deal with (shortest round-trip, no exponent for normal ranges).
public func jsNumberString(_ n: Double) -> String {
    if n.isNaN { return "NaN" }
    if n == n.rounded() && abs(n) < 1e15 { return String(Int64(n)) }
    var s = "\(n)"
    if s.contains("e") {
        // expand small exponents (JS uses fixed notation down to 1e-7)
        for d in 1...20 {
            let f = String(format: "%.\(d)f", n)
            if Double(f) == n { s = f; break }
        }
    }
    return s
}

/// JS `Number.prototype.toFixed(d)`.
public func toFixed(_ n: Double, _ d: Int) -> String {
    var s = String(format: "%.\(d)f", n)
    // JS rounds exact ties away from zero (printf rounds them to even)
    if d < 17 {
        let scaled = abs(n) * pow(10, Double(d))
        if scaled < 1e15, scaled - scaled.rounded(.down) == 0.5 {
            let up = (scaled.rounded(.down) + 1) / pow(10, Double(d))
            s = String(format: "%.\(d)f", n < 0 ? -up : up)
        }
    }
    if s.hasPrefix("-"), Double(s) == 0 { s.removeFirst() }
    return s
}

/// JS `Math.round` (half rounds toward +infinity)
@inline(__always) func jsRound(_ x: Double) -> Double { (x + 0.5).rounded(.down) }

public func roundTo(_ n: Double, _ d: Int) -> Double {
    let f = pow(10.0, Double(d))
    return jsRound(n * f) / f
}

@inline(__always) func sign(_ x: Double) -> Double { x > 0 ? 1 : x < 0 ? -1 : 0 }
