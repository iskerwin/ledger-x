// The measuring preview only: adzuki beside LedgerKit on this phone's ledger, timed. adzuki's Swift declares `Ledger`,
// `LedgerError`, `Posting` and others, so this is the one file that imports it, and names are qualified here.
import Foundation
import Adzuki
import LedgerKit

extension Store {
    /// adzuki and LedgerKit on the ledger as it is on this phone (the downloaded files and the queue), timed
    func measureAdzuki() async -> String {
        guard let tree else { return "没有下载好的账本" }
        let files = tree.files, main = self.main, ops = pending
        return await Task.detached(priority: .userInitiated) { AdzukiMeasure.run(files: files, main: main, ops: ops) }.value
    }
}

enum AdzukiMeasure {
    /// the repository as adzuki sees it: an absolute root, as Beancount makes every path absolute
    static let base = "/ledger/"
    static let runs = 5

    static func run(files: [String: String], main: String, ops: [Op]) -> String {
        let paths = Set(files.keys).union(ops.filter { $0.kind == .insert || $0.kind == .write }.map(\.path))
        // as Store.loadWith reads a file: the cached text with the queue applied
        let read = { (path: String) throws -> String in
            var text = ""
            if let sha = files[path] {
                guard let t = BlobCache.get(sha) else { throw SourceError.Other(message: "not downloaded: \(path)") }
                text = t
            } else if !paths.contains(path) { throw SourceError.NotFound }
            return try applyOps(text, path: path, ops: ops)
        }

        // first run, from the cache: what the engine reads is kept for the runs from memory
        let live = Repo(paths: paths, read: read)
        let (adzCold, adz) = timed { Adzuki.loadLedger(root: base + main, source: live) }
        let texts = live.texts
        let memory = Repo(paths: paths) { p in
            if let t = texts[p] { return t }
            return try read(p)
        }
        let adzMemory = (0..<runs).map { _ in timed { Adzuki.loadLedger(root: base + main, source: memory) }.0 }

        let (kitCold, kit) = timed { Store.loadWith(files: files, main: main, ops: ops) }
        let kitMemory = (0..<runs).map { _ in
            timed {
                LedgerKit.loadLedger(root: main, listFiles: { Array(paths) }) { p in
                    if let t = texts[p] { return t }
                    return try read(p)
                }
            }.0
        }

        func ms(_ s: Double) -> String { String(format: "%.0f ms", s * 1000) }
        func median(_ xs: [Double]) -> Double { xs.sorted()[xs.count / 2] }
        let hard = kit.errors.filter { !$0.soft }.count
        return """
        adzuki：\(adz.files.count) 个文件，\(adz.directives.count) 条指令，\(adz.errors.count) 个错误
        LedgerKit：\(kit.files.count) 个文件，\(kit.entries.count) 条，\(hard) 个错误
        adzuki 从缓存 \(ms(adzCold))；内存 首次 \(ms(adzMemory[0]))，中位 \(ms(median(adzMemory)))
        LedgerKit 从缓存 \(ms(kitCold))；内存 首次 \(ms(kitMemory[0]))，中位 \(ms(median(kitMemory)))
        """
    }

    static func timed<T>(_ body: () -> T) -> (Double, T) {
        let start = ContinuousClock.now
        let v = body()
        let d = ContinuousClock.now - start
        return (Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18, v)
    }
}

/// The repository's files for adzuki, under `AdzukiMeasure.base`: `read` gives a file's text, `paths` are all of them
/// (for include globs, `exists` and the documents folders).
final class Repo: FileSource, @unchecked Sendable {
    let paths: Set<String>
    let dirs: Set<String>
    private let readText: (String) throws -> String
    private let lock = NSLock()
    private var kept: [String: String] = [:]

    init(paths: Set<String>, read: @escaping (String) throws -> String) {
        self.paths = paths
        var dirs: Set<String> = [""]
        for p in paths {
            var parts = p.split(separator: "/").dropLast()
            while !parts.isEmpty { dirs.insert(parts.joined(separator: "/")); parts.removeLast() }
        }
        self.dirs = dirs
        readText = read
    }

    /// the texts read so far, by repository path
    var texts: [String: String] { lock.lock(); defer { lock.unlock() }; return kept }

    /// a path under the root, as a repository path ("" for the root); nil outside it
    private func inside(_ path: String) -> String? {
        guard path.hasPrefix(AdzukiMeasure.base) || path + "/" == AdzukiMeasure.base else { return nil }
        var out: [Substring] = []
        for part in path.dropFirst(AdzukiMeasure.base.count).split(separator: "/") {
            if part == "." { continue }
            if part == ".." { if out.isEmpty { return nil }; out.removeLast() } else { out.append(part) }
        }
        return out.joined(separator: "/")
    }

    private func outside(_ p: String) -> String { p.isEmpty ? String(AdzukiMeasure.base.dropLast()) : AdzukiMeasure.base + p }

    func read(path: String) throws -> String {
        guard let p = inside(path), paths.contains(p) else { throw SourceError.NotFound }
        let text = try readText(p)
        lock.lock(); kept[p] = text; lock.unlock()
        return text
    }

    func glob(pattern: String) throws -> [String] {
        guard let p = inside(pattern) else { return [] }
        // as Python's glob: `*` stops at a slash and skips names that start with a dot
        return paths.filter { fnmatch(p, $0, FNM_PATHNAME | FNM_PERIOD) == 0 }.sorted().map(outside)
    }

    func exists(path: String) -> Bool {
        guard let p = inside(path) else { return false }
        return paths.contains(p) || dirs.contains(p)
    }

    func walk(top: String) throws -> [WalkDir] {
        guard let t = inside(top), dirs.contains(t) else { return [] }
        func children(_ d: String) -> (dirs: [String], files: [String]) {
            let pre = d.isEmpty ? "" : d + "/"
            let under = { (s: String) in s.hasPrefix(pre) && s.count > pre.count && !s.dropFirst(pre.count).contains("/") }
            return (dirs.filter(under).map { String($0.dropFirst(pre.count)) }.sorted(),
                    paths.filter(under).map { String($0.dropFirst(pre.count)) }.sorted())
        }
        var out: [WalkDir] = []
        // top-down, as os.walk: a folder, then each of its folders in name order
        func visit(_ d: String, as shown: String) {
            let c = children(d)
            out.append(WalkDir(root: shown, dirs: c.dirs, files: c.files))
            for name in c.dirs { visit(d.isEmpty ? name : d + "/" + name, as: shown + "/" + name) }
        }
        visit(t, as: top.hasSuffix("/") ? String(top.dropLast()) : top)
        return out
    }
}
