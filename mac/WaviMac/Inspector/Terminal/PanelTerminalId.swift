// The PTY ids of the right panel's 终端 shells (src/shared/panel-terminal.ts, PRD F17): `panel-<worktreeId>-<n>`, so
// they never collide with a session's id and the shells the pty daemon still runs after a relaunch are found again by
// their worktree.
import Foundation

enum PanelTerminalId {
  struct Ref: Equatable {
    var worktreeId: String
    var n: Int
  }

  private static let prefix = "panel-"

  /// The PTY id of the worktree's `n`th panel shell.
  static func make(_ worktreeId: String, _ n: Int) -> String { "\(prefix)\(worktreeId)-\(n)" }

  /// The worktree and number of a panel shell's id; nil for any other id (a workspace session's). The worktree id may
  /// itself contain dashes: the number is the last part (`^panel-(.+)-([1-9]\d*)$`).
  static func parse(_ id: String) -> Ref? {
    guard id.hasPrefix(prefix), let dash = id.lastIndex(of: "-") else { return nil }
    let worktreeId = String(id[id.index(id.startIndex, offsetBy: prefix.count)..<dash])
    let digits = id[id.index(after: dash)...]
    guard !worktreeId.isEmpty, let first = digits.first, first != "0", digits.allSatisfy({ ("0"..."9").contains($0) }),
      let n = Int(digits)
    else { return nil }
    return Ref(worktreeId: worktreeId, n: n)
  }

  static func isPanel(_ id: String) -> Bool { parse(id) != nil }

  /// The number for the worktree's next shell: one past the highest among `ids` (1 when it has none).
  static func nextNumber(_ ids: some Sequence<String>, worktreeId: String) -> Int {
    var high = 0
    for id in ids {
      if let ref = parse(id), ref.worktreeId == worktreeId, ref.n > high { high = ref.n }
    }
    return high + 1
  }
}
