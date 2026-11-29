// The ledger read by adzuki (Beancount's rules in Rust) as LedgerKit's `Ledger`. The one file that imports Adzuki:
// its Swift declares `Ledger`, `Posting`, `LedgerError` and others, so here LedgerKit's own types are the unqualified
// names and adzuki's are written `Adzuki.…`.
import Foundation
import Adzuki

/// the adzuki release this LedgerKit is built with (`Adzuki.version()`)
public func adzukiVersion() -> String { Adzuki.version() }

func adzukiLedgerType(_ l: Adzuki.Ledger) -> Ledger.Type { Ledger.self }
