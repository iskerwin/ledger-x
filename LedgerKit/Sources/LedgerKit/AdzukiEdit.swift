// The queue's edits on a file's text, made by adzuki (`editLines`). An edit names what it changes by its text, so it
// can be made again on whatever another device has pushed meanwhile. Like AdzukiLoad.swift, this file imports Adzuki,
// so adzuki's own types are written `Adzuki.…`.
import Foundation
import Adzuki

/// a line number as adzuki takes it; one that can't be a line (below 1) stays one that is never there
private func lineNumber(_ n: Int?) -> UInt32? { n.map { UInt32(clamping: $0) } }

/// insert a formatted entry into a file, keeping date order
/// (after the last dated entry whose date <= new date)
public func insertEntry(_ text: String, _ entryText: String, _ date: String) -> String {
    editLines(text: text, edit: .insert(entry: entryText, date: date)) ?? text
}

/// remove the first line equal to `line` (ignoring trailing spaces), leaving blank lines alone
public func removeLine(_ text: String, _ line: String) -> String? {
    editLines(text: text, edit: .removeLine(line: line))
}

/// replace an entry (matched line by line, ignoring trailing spaces) with new text, in place.
/// `anchorLine` is the 1-based first line. Several copies: only the one that still starts there.
/// One copy: that copy, even if its line has moved. No anchor: the first copy, as edits queued earlier did.
public func replaceBlock(_ text: String, _ old: String, _ new: String, anchorLine: Int? = nil) -> String? {
    editLines(text: text, edit: .replace(old: old, new: new, at: lineNumber(anchorLine)))
}

/// remove an entry, found as in `replaceBlock`, and one blank line beside it
public func removeBlock(_ text: String, _ old: String, anchorLine: Int? = nil) -> String? {
    editLines(text: text, edit: .remove(old: old, at: lineNumber(anchorLine)))
}

public func insertBalance(_ text: String, _ op: Op) -> String {
    editLines(text: text, edit: .balance(line: op.line ?? "", date: op.date ?? "", account: op.account ?? "",
                                         replacing: op.replace == true ? op.currency : nil)) ?? text
}

public func addLinkToHeader(_ text: String, _ op: Op) -> String? {
    guard let header = op.header else { return nil }
    return editLines(text: text, edit: .mark(header: header, at: lineNumber(op.headerLine), add: op.add ?? " ^" + (op.link ?? "")))
}

/// after the include lines for the same folder (e.g. the other years)
public func addInclude(_ text: String, _ line: String) -> String {
    editLines(text: text, edit: .include(line: line)) ?? text
}

/// rename an account (and its sub-accounts) everywhere in a file
public func renameAccount(_ text: String, from: String, to: String) -> String {
    editLines(text: text, edit: .renameAccount(from: from, to: to)) ?? text
}

/// how many times an account (or its sub-accounts) appears in a file
public func countAccount(_ text: String, _ name: String) -> Int { Int(Adzuki.countAccount(text: text, name: name)) }

/// every transaction paid to / received from `from` (and subscriptions naming it, in `payee:` metadata) now names
/// `to`; nothing else on the lines changes
public func renamePayee(_ text: String, from: String, to: String) -> String {
    editLines(text: text, edit: .renamePayee(from: from, to: to)) ?? text
}

/// how many headers and `payee:` lines name `name` in a file
public func countPayee(_ text: String, _ name: String) -> Int { Int(Adzuki.countPayee(text: text, name: name)) }
