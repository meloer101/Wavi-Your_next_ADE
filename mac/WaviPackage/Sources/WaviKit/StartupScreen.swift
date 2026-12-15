// What a session's visible terminal screen says about the agent's startup and dialogs (phase 2 · A6/A7). Port of
// src/shared/startup-screen.ts (and send-protocol.ts's detectBlockingDialog); Tests/WaviKitTests/Vectors/
// session-state-machine.json and startup-screen.json hold its outputs. The regular expressions are written out as
// UTF-16 searches.

/// The first-run dialogs that swallow keystrokes.
public enum BlockingDialog: String, Hashable, Sendable {
  case claudeTrust = "claude-trust"
  case codexTrust = "codex-trust"
  /// Codex's `Hooks need review` (0.167): a hook is new or changed.
  case codexHooks = "codex-hooks"
  case codexUpdate = "codex-update"
}

public struct ScreenReading: Hashable, Sendable {
  /// A first-run dialog that swallows keystrokes (trust, update).
  public var dialog: BlockingDialog?
  /// A shell / rc-file question waits for an answer (oh-my-zsh "Would you like to update? [Y/n]").
  public var prompt: Bool
  /// The agent's own UI (banner, input box footer) is on screen.
  public var agentUi: Bool
  /// Nothing but whitespace is on screen.
  public var blank: Bool
  /// Claude's idle input footer is showing: no permission / question dialog covers it.
  public var idleFooter: Bool
  /// Claude's permission / question dialog is up: a numbered choice above its `Esc to cancel` footer.
  public var askDialog: Bool
}

/// What the session is blocked on, for the status line and the Blocked card.
public enum BlockedReason: Hashable, Sendable {
  case dialog(BlockingDialog)
  case prompt
}

public enum StartupScreen {
  static let tailLines = 6
  /// A dialog with many options pushes its selected first one further up.
  static let dialogTailLines = 12

  private static let borderRun = JSRegex("─{8,}")
  private static let ultracodeInBorder = JSRegex(#"─\s*ultracode\s*─"#)
  private static let ultracodeAtEnd = JSRegex(#"─ ?ultracode\s*$"#)

  /// Whether ultracode is on, from a Claude TUI's screen (PRD F25, Figma 74D / 147N): its prompt box's top border
  /// carries the tag `ultracode` at its right end while it is on (2.1.322). Nil when no prompt box is on screen (a
  /// full-screen view, a dialog): nothing to say. (`ultracodeOnScreen`; the TS trims the line's end before the second
  /// test, which `\s*$` already allows.)
  public static func ultracodeOnScreen(_ screen: String) -> Bool? {
    var border = false
    for line in screen.jsSplit("\n") where borderRun.test(line) {
      border = true
      if ultracodeInBorder.test(line) || ultracodeAtEnd.test(line) { return true }
    }
    return border ? false : nil
  }

  /// Codex 0.167 asks `Trust this folder?` with `Trust and continue` / `Open restricted` (older ones `Do you trust the
  /// contents of this directory?`), and stops on `Hooks need review` (`Trust all and continue`) when a hook is new or
  /// changed.
  public static func detectBlockingDialog(_ screen: String) -> BlockingDialog? {
    if screen.jsIncludes("Yes, I trust this folder") { return .claudeTrust }
    if screen.jsIncludes("Do you trust the contents of this directory?") || screen.jsIncludes("Trust and continue") {
      return .codexTrust
    }
    if screen.jsIncludes("Hooks need review") && screen.jsIncludes("Trust all and continue") { return .codexHooks }
    if screen.jsIncludes("Update available!") && screen.jsIncludes("Skip until next version") { return .codexUpdate }
    return nil
  }

  static func tail(_ screen: String, _ count: Int = tailLines) -> String {
    let lines = screen.jsSplit("\n").filter { !JSText.trim(ArraySlice($0.utf16)).isEmpty }
    return lines.suffix(count).joined(separator: "\n")
  }

  /// `/\[[Yy]\/[Nn]\]|\[[Nn]\/[Yy]\]|\([Yy]\/[Nn]\)|\(yes\/no\)|Would you like to update|Press (?:any key|enter) to continue/i`
  static func shellPrompt(_ text: String) -> Bool {
    let lower = text.asciiLowercased
    return [
      "[y/n]", "[n/y]", "(y/n)", "(yes/no)", "would you like to update", "press any key to continue",
      "press enter to continue",
    ].contains { lower.jsIncludes($0) }
  }

  static func isWordUnit(_ u: UInt16) -> Bool { JSCheck.isAlnum(u) || u == 0x5F }

  /// `\bmode on\b`.
  static func modeOn(_ text: String) -> Bool {
    let units = Array(text.utf16)
    let needle = Array("mode on".utf16)
    guard units.count >= needle.count else { return false }
    return (0...(units.count - needle.count)).contains { at in
      units[at..<at + needle.count].elementsEqual(needle)
        && (at == 0 || !isWordUnit(units[at - 1]))
        && (at + needle.count == units.count || !isWordUnit(units[at + needle.count]))
    }
  }

  /// `/Claude Code v\d|\? for shortcuts|\bmode on\b|bypass permissions on|esc to interrupt/`
  static func claudeUi(_ text: String) -> Bool {
    if claudeVersion(text) { return true }
    return text.jsIncludes("? for shortcuts") || modeOn(text) || text.jsIncludes("bypass permissions on")
      || text.jsIncludes("esc to interrupt")
  }

  static func claudeVersion(_ text: String) -> Bool {
    let units = Array(text.utf16)
    let needle = Array("Claude Code v".utf16)
    guard units.count > needle.count else { return false }
    return (0..<(units.count - needle.count)).contains { at in
      units[at..<at + needle.count].elementsEqual(needle) && JSCheck.isDigit(units[at + needle.count])
    }
  }

  static func isLineTerminator(_ u: UInt16) -> Bool { u == 0x0A || u == 0x0D || u == 0x2028 || u == 0x2029 }

  /// `/OpenAI Codex|^\s*›/m`: `›` with only whitespace before it back to a line start (`\s` spans lines).
  static func codexUi(_ text: String) -> Bool {
    if text.jsIncludes("OpenAI Codex") { return true }
    let units = Array(text.utf16)
    for (at, unit) in units.enumerated() where unit == 0x203A {
      var j = at - 1
      var lineStart = false
      while j >= 0, JSText.isWhitespace(units[j]) {
        if isLineTerminator(units[j]) { lineStart = true }
        j -= 1
      }
      if j < 0 || lineStart { return true }
    }
    return false
  }

  /// `/\? for shortcuts|\bmode on\b|bypass permissions on/`
  static func idleFooterText(_ text: String) -> Bool {
    text.jsIncludes("? for shortcuts") || modeOn(text) || text.jsIncludes("bypass permissions on")
  }

  /// `/Esc to cancel|Do you want to|Enter to (?:select|confirm)/`: what Claude draws in place of the mode footer while a
  /// permission / question dialog is up.
  static func dialogFooter(_ text: String) -> Bool {
    ["Esc to cancel", "Do you want to", "Enter to select", "Enter to confirm"].contains { text.jsIncludes($0) }
  }

  /// `/❯\s*\d+\.\s/`
  static func claudeChoice(_ text: String) -> Bool {
    let units = Array(text.utf16)
    for (at, unit) in units.enumerated() where unit == 0x276F {
      var i = at + 1
      while i < units.count, JSText.isWhitespace(units[i]) { i += 1 }
      let digits = i
      while i < units.count, JSCheck.isDigit(units[i]) { i += 1 }
      if i > digits, i + 1 < units.count, units[i] == 0x2E, JSText.isWhitespace(units[i + 1]) { return true }
    }
    return false
  }

  public static func readScreen(_ kind: AgentKind, _ screen: String) -> ScreenReading {
    let dialog = detectBlockingDialog(screen)
    let claude = kind == .agent(.claude)
    let last = tail(screen)
    return ScreenReading(
      dialog: dialog,
      prompt: dialog == nil && shellPrompt(last),
      agentUi: kind == .shell ? false : claude ? claudeUi(screen) : codexUi(screen),
      blank: JSText.trim(ArraySlice(screen.utf16)).isEmpty,
      idleFooter: claude && idleFooterText(last) && !dialogFooter(last),
      askDialog: claude && last.jsIncludes("Esc to cancel") && claudeChoice(tail(screen, dialogTailLines))
    )
  }

  public static func blockedReasonOf(_ reading: ScreenReading) -> BlockedReason? {
    if let dialog = reading.dialog { return .dialog(dialog) }
    if reading.prompt { return .prompt }
    return nil
  }

  /// Sidebar / status text, in the style of `等你确认：…`.
  public static func blockedAction(_ reason: BlockedReason, lang: Lang) -> String {
    switch reason {
    case .dialog(.codexUpdate): localized("等你确认：更新提示", lang)
    case .dialog(.codexHooks): localized("等你确认：审查 hooks", lang)
    case .dialog: localized("等你确认：信任此文件夹", lang)
    case .prompt: localized("等你回答：终端里的提示", lang)
    }
  }
}
