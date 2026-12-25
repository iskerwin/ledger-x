import Foundation

/// The app's words for the errors a ledger can have. LedgerKit's own checks and adzuki's (Beancount's, read by
/// `AdzukiErrors`) both say them here, so the same problem reads the same whichever found it.
enum Said {
    static func notOpened(_ a: String) -> String { tr("账户未开立：\(a)", "Account not opened: \(a)") }
    static func notOpenUntil(_ a: String, _ open: String) -> String { tr("\(a) 在 \(open) 才开立", "\(a) is not open until \(open)") }
    static func closed(_ a: String, _ close: String) -> String { tr("\(a) 已于 \(close) 关闭", "\(a) was closed on \(close)") }
    static func notAllowed(_ a: String, _ c: String) -> String { tr("\(a) 不允许 \(c)", "\(a) does not allow \(c)") }
    static func openedTwice(_ a: String) -> String { tr("重复开立账户：\(a)", "Account opened twice: \(a)") }
    static func closingUnopened(_ a: String) -> String { tr("关闭了不存在的账户：\(a)", "Closing an account that was never opened: \(a)") }
    static func unbalanced(_ amounts: String) -> String { tr("不平衡 \(amounts)", "Unbalanced by \(amounts)") }
    static func balanceFailed(_ a: String, expected: String, got: String, diff: String) -> String {
        tr("余额断言失败：\(a) 应为 \(expected)，实际 \(got)（差 \(diff)）", "Balance failed: \(a) expected \(expected), got \(got) (off by \(diff))")
    }
    static func padUnused(_ a: String) -> String {
        tr("pad \(a) 没有生效：之后没有需要它补差额的余额断言", "pad \(a) has no effect: no balance assertion after it needed padding")
    }
    static func missingCommodity(_ c: String) -> String { tr("缺少 commodity 声明：\(c)（check_commodity）", "Missing commodity directive for \(c) (check_commodity)") }
    static func duplicate(of o: Entry) -> String {
        tr("与 \(o.file):\(o.line) 的指令完全相同（noduplicates）", "Exactly the same as the directive at \(o.file):\(o.line) (noduplicates)")
    }
    static func leafOnly(_ a: String) -> String { tr("\(a) 下面还有子账户，不能直接记账（leafonly）", "\(a) has accounts under it and cannot be booked to directly (leafonly)") }
    static func documentFolderMissing(_ d: String) -> String { tr("票据文件夹 \(d) 不存在", "Document folder \(d) does not exist") }
    static func documentDate(_ name: String) -> String { tr("票据文件名的日期不对：\(name)", "Invalid date in a document's file name: \(name)") }
    static func documentsUnlisted() -> String { tr("无法列出文件，option \"documents\" 未生效", "Cannot list the files: option \"documents\" not applied") }
    static func documentsAbsolute(_ d: String) -> String {
        tr("option \"documents\" 用的是电脑上的绝对路径 \(d)，App 只能找仓库里的文件夹", "option \"documents\" names a folder on a computer (\(d)); the app looks in the repository only")
    }
    static func documentMissing(_ path: String) -> String { tr("票据文件不存在：\(path)", "Document file does not exist: \(path)") }
    static func negativePrice(_ amount: String) -> String { tr("价格不能为负：\(amount)", "Negative prices are not allowed: \(amount)") }
    static func noLot(_ a: String, _ c: String, _ spec: String) -> String { tr("\(a) 找不到匹配的 \(c) 批次 {\(spec)}", "\(a): no \(c) lot matches {\(spec)}") }
    static func notEnough(_ a: String, _ c: String) -> String { tr("\(a) 的 \(c) 不够减", "\(a): not enough \(c) to reduce") }
    static func ambiguous(_ a: String, _ c: String, _ spec: String) -> String {
        tr("\(a) 有多个 \(c) 批次符合 {\(spec)}，STRICT 无法确定", "\(a): several \(c) lots match {\(spec)}; ambiguous under STRICT")
    }
    static func includeUnexpanded(_ inc: String) -> String { tr("无法展开 include \"\(inc)\"", "Cannot expand include \"\(inc)\"") }
    static func includeNoMatch(_ inc: String) -> String { tr("include \"\(inc)\" 没有匹配的文件", "include \"\(inc)\" matches no file") }
    static func pythonPlugin(_ name: String) -> String { tr("插件 \(name) 是 Python 写的，App 不运行它", "Plugin \(name) is Python, which the app does not run") }
    static func unrecognized(_ text: String) -> String { tr("无法识别：\(text)", "Unrecognized: \(text)") }
}
