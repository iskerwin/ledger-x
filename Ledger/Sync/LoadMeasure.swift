// The measuring preview only (not merged): how long loading takes on this phone's ledger, in memory: a full load,
// and reloads after one change (an amount, a transaction in the middle of a file, one at the end), split by stage. Nothing is written to the ledger or the queue.
import Foundation
import LedgerKit

extension Store {
    /// on the ledger as it is on this phone (the downloaded files and the queue)
    func measureLoad() async -> String {
        guard let tree else { return "没有下载好的账本" }
        let files = tree.files, main = self.main, ops = pending
        return await Task.detached(priority: .userInitiated) { LoadMeasure.run(files: files, main: main, ops: ops) }.value
    }
}

enum LoadMeasure {
    static let runs = 5

    static func run(files: [String: String], main: String, ops: [Op]) -> String {
        let paths = Array(Set(files.keys).union(ops.filter { $0.kind == .insert || $0.kind == .write }.map(\.path)))
        var texts: [String: String] = [:]
        for p in paths {
            let base = files[p].flatMap { BlobCache.get($0) } ?? ""
            texts[p] = (try? applyOps(base, path: p, ops: ops)) ?? base
        }
        let fixed = texts
        let read = { (p: String) throws -> String in
            guard let t = fixed[p] else { throw CocoaError(.fileNoSuchFile) }
            return t
        }

        // full loads, as every save did before
        var full: [(Double, (Double, Double, Double))] = []
        var L: Ledger?
        for _ in 0..<runs {
            let s = LedgerSession()
            let (t, l) = timed { s.load(root: main, listFiles: { paths }, readFile: read) }
            full.append((t, s.lastTimes)); L = l
        }
        guard let L else { return "" }

        // reloads after one change, in memory, each from the state the one before left: the latest transaction's
        // first amount (one digit, the same length), a transaction put in the middle of its file, one at the end
        typealias Times = [(Double, (Double, Double, Double))]
        let latest = L.txns.last { !$0.synthetic && !$0.src.isEmpty && $0.postings.first.map { !$0.interpolated && $0.units != nil } == true }
        var edits: Times = [], middle: Times = [], end: Times = []
        var stages: [[(String, Double)]] = []
        var probes: [(packed: Double, decoded: Double)] = []
        if let t = latest, let base = fixed[t.file], let r = base.range(of: t.src) {
            let session = LedgerSession()
            _ = session.load(root: main, listFiles: { paths }, readFile: read)
            func reload(_ text: String) -> Double {
                var changed = fixed
                changed[t.file] = text
                let snapshot = changed
                return timed {
                    session.load(root: main, listFiles: { paths }) { p in
                        guard let t = snapshot[p] else { throw CocoaError(.fileNoSuchFile) }
                        return t
                    }
                }.0
            }
            let lines = t.src.components(separatedBy: "\n")
            for i in 0..<runs {
                // one digit of the first amount, a different one each time
                guard lines.count > 1, let d = lines[1].firstIndex(where: \.isNumber) else { break }
                var line = lines[1]
                line.replaceSubrange(d...d, with: String((i % 9) + 1))
                var text = base
                text.replaceSubrange(r, with: ([lines[0], line] + lines.dropFirst(2)).joined(separator: "\n"))
                edits.append((reload(text), session.lastTimes))
                stages.append(session.lastStages)
                probes.append(session.probe())
            }
            // the transaction again, before the one in the middle of the file; then at the end
            let inFile = L.txns.filter { $0.file == t.file && !$0.synthetic && !$0.src.isEmpty }
            if let m = inFile.dropFirst(inFile.count / 2).first, let at = base.range(of: m.src) {
                var text = base
                text.insert(contentsOf: t.src + "\n\n", at: at.lowerBound)
                for i in 0..<runs * 2 {
                    let s = reload(i % 2 == 0 ? text : base)
                    if i % 2 == 0 { middle.append((s, session.lastTimes)) }
                }
            }
            for i in 0..<runs * 2 {
                let s = reload(i % 2 == 0 ? base + "\n" + t.src + "\n" : base)
                if i % 2 == 0 { end.append((s, session.lastTimes)) }
            }
        }

        func med(_ xs: [Double]) -> Double { xs.isEmpty ? 0 : xs.sorted()[xs.count / 2] }
        func ms(_ s: Double) -> String { String(format: "%.0f", s * 1000) }
        func line(_ name: String, _ xs: [(Double, (Double, Double, Double))]) -> String {
            guard !xs.isEmpty else { return "\(name)：没有可改的交易" }
            let m = xs.sorted { $0.0 < $1.0 }[xs.count / 2]
            return "\(name) 中位 \(ms(m.0)) ms（读文件 \(ms(m.1.0)) + adzuki \(ms(m.1.1)) + 整理 \(ms(m.1.2))）"
        }
        let hard = L.errors.filter { !$0.soft }.count
        // each stage's median over the runs
        let split = (stages.first ?? []).indices.map { i -> String in
            let xs = stages.map { $0[i].1 }.sorted()
            return "\(stages[0][i].0) \(ms(xs[xs.count / 2]))"
        }.joined(separator: " · ")
        return """
        \(L.files.count) 个文件，\(L.entries.count) 条，\(hard) 个错误
        \(line("完整读账", full))
        \(line("改一个金额后", edits))
        \(line("中间插入一笔后", middle))
        \(line("末尾加一笔后", end))
        整理：\(split)
        adzuki：没改动时 打包 \(ms(med(probes.map(\.packed)))) · 打包并读入 Swift \(ms(med(probes.map(\.decoded))))
        """
    }

    static func timed<T>(_ body: () -> T) -> (Double, T) {
        let start = ContinuousClock.now
        let v = body()
        let d = ContinuousClock.now - start
        return (Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18, v)
    }
}
