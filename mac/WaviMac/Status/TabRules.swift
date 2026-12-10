// Which session a tab key or a close lands on (ports of src/renderer/session-header/tabs-model.ts, the neighbour rule
// of src/renderer/state/workspace-model.ts `closeSession` and src/renderer/sidebar/model.ts `sessionForShortcut`).
enum TabRules {
  /// ⌃Tab / ⇧⌘] (`delta` 1) and ⌃⇧Tab / ⇧⌘[ (-1): the neighbouring tab, wrapping round. Nil when `current` is not one
  /// of `tabs` or there is no other tab.
  static func step(_ tabs: [String], from current: String, by delta: Int) -> String? {
    guard let at = tabs.firstIndex(of: current), tabs.count > 1 else { return nil }
    return tabs[((at + delta) % tabs.count + tabs.count) % tabs.count]
  }

  /// The session shown after `closing` closes: the next tab of its worktree, else the previous one, else the session
  /// that takes its place in the whole list (`all`, in order), else the one before it. Nil when nothing is left.
  static func neighbour(closing: String, tabs: [String], all: [String]) -> String? {
    if let at = tabs.firstIndex(of: closing) {
      if at + 1 < tabs.count { return tabs[at + 1] }
      if at > 0 { return tabs[at - 1] }
    }
    guard let at = all.firstIndex(of: closing) else { return nil }
    let rest = all.filter { $0 != closing }
    if at < rest.count { return rest[at] }
    return rest.last
  }

  /// ⌘1–⌘9: the nth session the sidebar shows (collapsed projects hide theirs).
  static func nth(_ n: Int, visible: [String]) -> String? {
    guard (1...9).contains(n), n <= visible.count else { return nil }
    return visible[n - 1]
  }
}
