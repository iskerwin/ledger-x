// The ledger read by adzuki (Beancount's rules in Rust) as LedgerKit's `Ledger`. The one file that imports Adzuki:
// its Swift declares `Ledger`, `Posting`, `LedgerError` and others, so here LedgerKit's own types are the unqualified
// names and adzuki's are written `Adzuki.…`.
import Foundation
import Adzuki

/// the adzuki release this LedgerKit is built with (`Adzuki.version()`)
public func adzukiVersion() -> String { Adzuki.version() }

/// adzuki's full load of `root` (a repository path) from these files, and the texts it read
func adzukiRead(root: String, paths: Set<String>, read: @escaping (String) throws -> String) -> (Adzuki.Ledger, [String: String]) {
    let repo = Repo(paths: paths, read: read)
    let l = Adzuki.loadLedger(root: Repo.base + root, source: repo)
    return (l, repo.texts)
}

/// The repository's files for adzuki, under `Repo.base`: `read` gives a file's text, `paths` are all of them
/// (for include globs, `exists` and the documents folders).
final class Repo: Adzuki.FileSource, @unchecked Sendable {
    /// the repository as adzuki sees it: an absolute root, as Beancount makes every path absolute
    static let base = "/ledger/"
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
        guard let p = inside(path), paths.contains(p) else { throw Adzuki.SourceError.NotFound }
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

    func walk(top: String) throws -> [Adzuki.WalkDir] {
        guard let t = inside(top), dirs.contains(t) else { return [] }
        func children(_ d: String) -> (dirs: [String], files: [String]) {
            let pre = d.isEmpty ? "" : d + "/"
            let under = { (s: String) in s.hasPrefix(pre) && s.count > pre.count && !s.dropFirst(pre.count).contains("/") }
            return (dirs.filter(under).map { String($0.dropFirst(pre.count)) }.sorted(),
                    paths.filter(under).map { String($0.dropFirst(pre.count)) }.sorted())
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
