// The measuring preview only (not merged): how long the everyday load takes on this phone's ledger, now that
// adzuki reads, books and checks it and LedgerKit's Ledger is built from the result.
import Foundation
import LedgerKit

extension Store {
    /// `Store.loadWith` on the ledger as it is on this phone (the downloaded files and the queue), timed
    func measureLoad() async -> String {
        guard let tree else { return "没有下载好的账本" }
        let files = tree.files, main = self.main, ops = pending
        return await Task.detached(priority: .userInitiated) { LoadMeasure.run(files: files, main: main, ops: ops) }.value
    }
}

enum LoadMeasure {
    static let runs = 5

    static func run(files: [String: String], main: String, ops: [Op]) -> String {
        // first run, from the cache, as the app loads after opening
        let (cold, L) = timed { Store.loadWith(files: files, main: main, ops: ops) }
        // then from memory: the same texts, read once
        let paths = Set(files.keys).union(ops.filter { $0.kind == .insert || $0.kind == .write }.map(\.path))
        var texts: [String: String] = [:]
        for p in paths {
            if let sha = files[p], let t = BlobCache.get(sha) { texts[p] = (try? applyOps(t, path: p, ops: ops)) ?? t }
            else if files[p] == nil { texts[p] = (try? applyOps("", path: p, ops: ops)) ?? "" }
        }
        let memory = (0..<runs).map { _ in
            timed {
                loadLedger(root: main, listFiles: { Array(paths) }) { p in
                    guard let t = texts[p] else { throw CocoaError(.fileNoSuchFile) }
                    return t
                }
            }.0
        }
        func ms(_ s: Double) -> String { String(format: "%.0f ms", s * 1000) }
        let hard = L.errors.filter { !$0.soft }.count
        return """
        \(L.files.count) 个文件，\(L.entries.count) 条，\(hard) 个错误
        从缓存 \(ms(cold))
        内存 首次 \(ms(memory[0]))，中位 \(ms(memory.sorted()[runs / 2]))
        """
    }

    static func timed<T>(_ body: () -> T) -> (Double, T) {
        let start = ContinuousClock.now
        let v = body()
        let d = ContinuousClock.now - start
        return (Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18, v)
    }
}
