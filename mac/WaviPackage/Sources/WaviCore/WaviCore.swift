// Storage, hooks, git / gh, worktrees, dispatch and the `wavi` CLI, GUI drivers, schedules, issues, remote (PRD §6.21,
// ROADMAP N2). Depends on WaviKit only. So far: the profile directory, workspace.json and settings.json.

import Foundation

/// A new saved record's id: `<prefix>-<8 lowercase hex>` (session `s`, worktree `w`, project `p`, task `t`).
public enum EntityId {
  public static func make(_ prefix: String) -> String {
    "\(prefix)-\(UUID().uuidString.lowercased().prefix(8))"
  }
}
