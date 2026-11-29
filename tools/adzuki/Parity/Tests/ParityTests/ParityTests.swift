import Adzuki
import Darwin
import Foundation
import LedgerKit
import XCTest

/// Loads each of LedgerKit's fixture ledgers with LedgerKit and with adzuki (Beancount's rules) and lists where they
/// disagree: final balances, which balance assertions fail, and which lines have errors. Error text is not compared:
/// the app keeps its own messages.
final class ParityTests: XCTestCase {
    static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("LedgerKit/Tests/LedgerKitTests/Fixtures")

    func testFixturesLoadAlike() throws {
        let roots = try FileManager.default.subpathsOfDirectory(atPath: Self.fixtures.path)
            .filter { $0.hasSuffix("/main.bean") || $0 == "main.bean" }.sorted()
        XCTAssertFalse(roots.isEmpty, "no fixtures under \(Self.fixtures.path)")
        var report: [String] = []
        for root in roots {
            let folder = Self.fixtures.appendingPathComponent(root).deletingLastPathComponent()
            let differences = compare(folder: folder)
            print("\(root): \(differences.isEmpty ? "same" : "\(differences.count) differences")")
            report += differences.map { "\(root): \($0)" }
        }
        for line in report { print("  " + line) }
        XCTAssertTrue(report.isEmpty, "\(report.count) differences between LedgerKit and adzuki")
    }

    func compare(folder: URL) -> [String] {
        let base = folder.path + "/"
        let files = ((try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []).sorted()
        let kit = LedgerKit.loadLedger(root: "main.bean", listFiles: { files }) { path in
            try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
        }
        let adz = loadLedger(root: base + "main.bean", source: Disk())
        func relative(_ path: String) -> String { path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path }
        var out: [String] = []

        // Final balances, account by account.
        var balances: [String: [String: Double]] = [:]
        for d in adz.directives {
            guard case let .transaction(_, _, _, _, _, postings) = d.kind else { continue }
            for p in postings {
                guard let n = p.units?.number.flatMap(Double.init), let c = p.units?.currency else { continue }
                balances[p.account, default: [:]][c, default: 0] += n
            }
        }
        for account in Set(balances.keys).union(kit.final.keys).sorted() {
            let a = balances[account] ?? [:], k = kit.final[account] ?? [:]
            for c in Set(a.keys).union(k.keys).sorted() {
                let x = a[c] ?? 0, y = k[c] ?? 0
                if abs(x - y) > 1e-6 { out.append("balance \(account) \(c): adzuki \(x), LedgerKit \(y)") }
            }
        }

        // Balance assertions that fail.
        let adzFailed = Set(adz.errors.filter { $0.kind == "BalanceError" }.map { "\(relative($0.file)):\($0.line)" })
        let kitFailed = Set(kit.balanceResults.filter { !$0.ok }.map { "\($0.entry.file):\($0.entry.line)" })
        for at in adzFailed.subtracting(kitFailed).sorted() { out.append("assertion fails only in adzuki: \(at)") }
        for at in kitFailed.subtracting(adzFailed).sorted() { out.append("assertion fails only in LedgerKit: \(at)") }

        // Lines with errors (soft errors are LedgerKit's notes, not bean-check failures). A plugin may report at
        // `<plugin>:0`, with no line, where LedgerKit names the line and ends the message with `（plugin）`: those
        // are compared by count.
        var unplaced: [String: Int] = [:]
        for e in adz.errors where e.file.hasPrefix("<") && e.file.hasSuffix(">") && e.file != "<load>" {
            unplaced[String(e.file.dropFirst().dropLast()), default: 0] += 1
        }
        func plugin(_ e: LedgerKit.LedgerError) -> String? {
            unplaced.keys.first { e.msg.hasSuffix("（\($0)）") || e.msg.hasSuffix("(\($0))") }
        }
        for name in unplaced.keys.sorted() {
            let kit = kit.errors.filter { !$0.soft && plugin($0) == name }.count
            if kit != unplaced[name] { out.append("\(name) errors: adzuki \(unplaced[name]!), LedgerKit \(kit)") }
        }
        var adzErrors: [String: String] = [:]
        for e in adz.errors where unplaced[String(e.file.dropFirst().dropLast())] == nil {
            let at = "\(relative(e.file)):\(e.line)"
            adzErrors[at] = adzErrors[at] ?? "\(e.kind): \(e.message)"
        }
        var kitErrors: [String: String] = [:]
        for e in kit.errors where !e.soft && plugin(e) == nil {
            let at = "\(e.file ?? "?"):\(e.line ?? 0)"
            kitErrors[at] = kitErrors[at] ?? e.msg
        }
        for at in Set(adzErrors.keys).subtracting(kitErrors.keys).sorted() { out.append("error only in adzuki at \(at): \(adzErrors[at]!)") }
        for at in Set(kitErrors.keys).subtracting(adzErrors.keys).sorted() { out.append("error only in LedgerKit at \(at): \(kitErrors[at]!)") }
        return out
    }
}

/// The disk as adzuki's own `FsSource` sees it: glob(3) sorted (Python's glob, without `**`), `os.walk` top-down.
final class Disk: FileSource, @unchecked Sendable {
    func read(path: String) throws -> String {
        guard FileManager.default.fileExists(atPath: path) else { throw SourceError.NotFound }
        do { return try String(contentsOfFile: path, encoding: .utf8) } catch { throw SourceError.Other(message: "\(error)") }
    }

    func glob(pattern: String) throws -> [String] {
        var g = glob_t()
        defer { globfree(&g) }
        guard Darwin.glob(pattern, 0, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_pathc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }.sorted()
    }

    func exists(path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    func walk(top: String) throws -> [WalkDir] {
        var out: [WalkDir] = []
        func into(_ root: String) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return }
            var dirs: [String] = [], files: [String] = []
            for name in names {
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: root + "/" + name, isDirectory: &isDir)
                if isDir.boolValue { dirs.append(name) } else { files.append(name) }
            }
            dirs.sort(); files.sort()
            out.append(WalkDir(root: root, dirs: dirs, files: files))
            for d in dirs { into(root + "/" + d) }
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: top, isDirectory: &isDir), isDir.boolValue { into(top) }
        return out
    }
}
