// 设置 · 快捷键 (Figma 139G): every shortcut, grouped by where it works, read-only. The port of
// src/renderer/settings/shortcut-list.ts with the accelerators of src/shared/shortcuts.ts `SHORTCUTS` and
// src/renderer/panels/files/keys.ts `FILE_SHORTCUTS` written out, and `formatAccelerator` of
// src/renderer/ui/menu-model.ts (PRD §6.21). The rows' words are the app's. Replayed against
// Vectors/shortcut-list.json.

public enum ShortcutList {
  public struct Row: Hashable, Sendable {
    public let id: String
    /// Electron accelerators, `Space`, or `click:<modifier>` for a modified click.
    public let keys: [String]
    /// The keys are the two ends of a range (⌘1 – ⌘9), not alternatives.
    public let range: Bool

    public init(_ id: String, _ keys: [String], range: Bool = false) {
      self.id = id
      self.keys = keys
      self.range = range
    }
  }

  public struct Group: Hashable, Sendable {
    public let id: String
    public let rows: [Row]

    public init(id: String, rows: [Row]) {
      self.id = id
      self.rows = rows
    }
  }

  public static let groups: [Group] = [
    Group(
      id: "sessions",
      rows: [
        Row("new-session", ["CmdOrCtrl+N"]),
        Row("close-session", ["CmdOrCtrl+W"]),
        Row("new-tab", ["CmdOrCtrl+T"]),
        Row("switch-tab", ["Shift+CmdOrCtrl+]", "Shift+CmdOrCtrl+[", "Ctrl+Tab", "Ctrl+Shift+Tab"]),
        Row("command-palette", ["CmdOrCtrl+K"]),
        Row("nth", ["CmdOrCtrl+1", "CmdOrCtrl+9"], range: true),
        Row("next-attention", ["CmdOrCtrl+J"]),
        Row("toggle-overview", ["CmdOrCtrl+Shift+A"]),
        Row("find", ["CmdOrCtrl+F"]),
        Row("merge-worktree", ["Shift+CmdOrCtrl+M"]),
        Row("quit-all", ["Alt+CmdOrCtrl+Q"]),
      ]),
    Group(
      id: "window",
      rows: [
        Row("open-project", ["CmdOrCtrl+O"]),
        Row("open-project-in-window", ["Shift+CmdOrCtrl+O"]),
        Row("toggle-sidebar", ["CmdOrCtrl+B"]),
        Row("toggle-right-panel", ["Shift+CmdOrCtrl+B"]),
        Row("settings", ["CmdOrCtrl+,"]),
        Row("open-usage", ["Shift+CmdOrCtrl+U"]),
        Row("open-schedules", ["Shift+CmdOrCtrl+T"]),
        Row("font-size", ["CmdOrCtrl+Plus", "CmdOrCtrl+-", "CmdOrCtrl+0"]),
        Row("fullscreen", ["Ctrl+CmdOrCtrl+F"]),
      ]),
    Group(
      id: "split",
      rows: [
        Row("split-right", ["CmdOrCtrl+D"]),
        Row("split-down", ["Shift+CmdOrCtrl+D"]),
        Row("close-pane", ["Alt+CmdOrCtrl+W"]),
        Row(
          "focus-pane",
          ["Alt+CmdOrCtrl+Left", "Alt+CmdOrCtrl+Right", "Alt+CmdOrCtrl+Up", "Alt+CmdOrCtrl+Down"]),
      ]),
    Group(
      id: "terminal",
      rows: [
        Row("delete-line", ["CmdOrCtrl+Backspace"]),
        Row("line-ends", ["CmdOrCtrl+Left", "CmdOrCtrl+Right"]),
        Row("word", ["Alt+Left", "Alt+Right"]),
        Row("find-steps", ["Enter", "Shift+Enter", "Escape"]),
        Row("open-link", ["click:CmdOrCtrl"]),
        Row("paste-file", ["CmdOrCtrl+V"]),
      ]),
    Group(
      id: "browser",
      rows: [
        Row("address", ["CmdOrCtrl+L"]),
        Row("reload", ["CmdOrCtrl+R", "Shift+CmdOrCtrl+R"]),
        Row("history", ["CmdOrCtrl+[", "CmdOrCtrl+]"]),
        Row("annotate", ["Shift+CmdOrCtrl+E"]),
        Row("port-outside", ["click:Alt"]),
      ]),
    Group(
      id: "files",
      rows: [
        Row("file-preview", ["Enter"]),
        Row("file-open", ["CmdOrCtrl+Enter"]),
        Row("file-reveal", ["CmdOrCtrl+Shift+R"]),
        Row("file-insert", ["CmdOrCtrl+Shift+I"]),
        Row("file-copy", ["Alt+CmdOrCtrl+C"]),
      ]),
    Group(
      id: "sheets",
      rows: [
        Row("sheet-confirm", ["CmdOrCtrl+Enter"]),
        Row("sheet-cancel", ["Escape"]),
        Row("chat", ["Enter", "Shift+Enter", "Escape"]),
        Row("board", ["/", "Space", "Enter"]),
        Row("multi-pick", ["click:CmdOrCtrl", "click:Shift"]),
      ]),
  ]

  /// One key as drawn: the menus' spelling (⇧⌘M, esc), a modifier and the word for click, or the word for space.
  public static func keyText(_ key: String, click: String, space: String) -> String {
    if key.hasPrefix("click:") {
      return "\(String(accelerator("\(key.dropFirst("click:".count))+x").dropLast())) \(click)"
    }
    if key == "Space" { return space }
    return accelerator(key)
  }

  private static let modifiers: [String: (symbol: String, order: Int)] = [
    "ctrl": ("⌃", 0), "control": ("⌃", 0), "alt": ("⌥", 1), "option": ("⌥", 1), "shift": ("⇧", 2),
    "cmd": ("⌘", 3), "command": ("⌘", 3), "cmdorctrl": ("⌘", 3), "commandorcontrol": ("⌘", 3),
  ]

  private static let keySymbols = [
    "plus": "+", "enter": "↵", "return": "↵", "escape": "esc", "backspace": "⌫", "delete": "⌦", "left": "←",
    "right": "→", "up": "↑", "down": "↓",
  ]

  /// 'CmdOrCtrl+Shift+A' → '⇧⌘A', in macOS modifier order (⌃⌥⇧⌘) (`formatAccelerator`).
  public static func accelerator(_ accelerator: String) -> String {
    var parts = accelerator.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
    let key = parts.popLast() ?? ""
    // A stable sort, as `Array.prototype.sort`.
    let mods = parts.compactMap { modifiers[$0.lowercased()] }.enumerated()
      .sorted { ($0.element.order, $0.offset) < ($1.element.order, $1.offset) }
      .map(\.element.symbol)
    return mods.joined() + (keySymbols[key.lowercased()] ?? (key.utf16.count == 1 ? key.uppercased() : key))
  }
}
