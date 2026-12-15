// How text gets into an agent's TUI (PRD §6.9): the port of src/shared/send-protocol.ts, replayed against
// Tests/WaviKitTests/Vectors/send-protocol.json (src/shared/send-protocol.vectors.test.ts). Pure: it decides WHAT to
// write; WaviCore's SendExecutor performs it. Lengths are UTF-16 code units and whitespace is JavaScript's, as in the TS.
import Foundation

/// One step of a send.
public enum SendStep: Hashable, Sendable {
  /// Raw bytes to the PTY.
  case write(String)
  /// Block until any needle is visible in the terminal, or fail after `timeoutMs`. "Visible": some needle occurs more
  /// often in the screen than it did when the plan started (a stale copy in the scrollback does not count).
  case waitForText(needles: [String], timeoutMs: Int)
  case delay(ms: Int)
}

/// Per-agent facts about how the TUI composer reacts to pasted text.
public struct AgentSendProfile: Hashable, Sendable {
  /// A paste with MORE UTF-16 units than this collapses into a placeholder (nil: no limit).
  public let placeholderOverChars: Int?
  /// A paste with at least this many `\n` collapses into a placeholder (nil: the line count is irrelevant).
  public let placeholderAtNewlines: Int?
  /// The placeholder's start, e.g. `[Pasted text` of `[Pasted text #3 +4 lines]` (nil: none known).
  public let placeholderNeedle: String?
  /// Wait between "the paste is visible" and the submitting `\r`.
  public let preEnterDelayMs: Int
}

/// Why nothing may be typed into a session now (`sendRefusal`).
public enum SendRefusal: String, Hashable, Sendable {
  /// A startup dialog (trust, update) swallows the keys.
  case confirmDialog
  /// A menu over the agent's input line (Claude's `/rate-limit-options` or a permission dialog, Codex's switch-model
  /// pop-up) takes them as a choice.
  case choiceMenu

  public func text(_ lang: Lang) -> String {
    switch self {
    case .confirmDialog: localized("终端里有确认框，请先在终端中处理", lang)
    case .choiceMenu: localized("终端里有选择框，请先在终端中处理", lang)
    }
  }
}

public enum SendProtocol {
  public static let pasteStart = "\u{1b}[200~"
  public static let pasteEnd = "\u{1b}[201~"
  public static let submitKey = "\r"
  /// Alt+Enter: a newline in Claude Code's composer without submitting.
  public static let newlineKey = "\u{1b}\r"
  /// Gap between the `/` keystroke and the bracketed paste carrying the rest of a slash command.
  public static let slashKeyGapMs = 150
  /// "Typed" delivery (no bracketed paste), for Claude `/cmd` text that would otherwise become a placeholder.
  public static let typedChunkChars = 100
  public static let typedChunkGapMs = 15

  private static let needleMaxChars = 20
  private static let waitBaseMs = 2000
  private static let waitMsPerKB = 25.0
  private static let waitMaxMs = 20_000
  private static let shellEnterDelayMs = 20

  // MARK: Profiles

  /// Claude Code 2.1.296: >800 chars or >=3 newlines -> `[Pasted text #N]` / `[Pasted text #N +K lines]`. Codex 0.142.5:
  /// >1000 chars -> `[Pasted Content N chars]`; 150 ms covers its 120 ms paste-burst window.
  static let claude = AgentSendProfile(
    placeholderOverChars: 800, placeholderAtNewlines: 3, placeholderNeedle: "[Pasted text", preEnterDelayMs: 60)
  static let codex = AgentSendProfile(
    placeholderOverChars: 1000, placeholderAtNewlines: nil, placeholderNeedle: "[Pasted Content", preEnterDelayMs: 150)
  /// Pi 1.5.2, read from pi-tui `Editor.handlePaste` (not measured in a terminal): more than 10 lines or 1000 chars.
  static let pi = AgentSendProfile(
    placeholderOverChars: 1000, placeholderAtNewlines: 10, placeholderNeedle: "[paste #", preEnterDelayMs: 150)
  /// The CLIs not measured: no placeholder assumed (the echo of the first line proves the paste arrived), and Enter
  /// waits as long as Codex's.
  static let generic = AgentSendProfile(
    placeholderOverChars: nil, placeholderAtNewlines: nil, placeholderNeedle: nil, preEnterDelayMs: 150)

  public static func profile(_ agent: CliAgent) -> AgentSendProfile {
    switch agent {
    case .claude: claude
    case .codex: codex
    case .pi: pi
    default: generic
    }
  }

  // MARK: Helpers

  public static func utf8ByteLength(_ text: String) -> Int { text.utf8.count }

  /// Timeout for "the pasted text shows up", scaled by UTF-8 BYTES (CJK is 3 bytes a char; Nimbalyst #1387).
  public static func pasteTimeoutMs(_ byteLength: Int) -> Int {
    min(waitMaxMs, waitBaseMs + Int((Double(byteLength) / 1024 * waitMsPerKB).rounded(.up)))
  }

  /// LF newlines, and no control characters that could end the bracketed paste early or be read by the TUI (ESC,
  /// Ctrl+C, …). Tabs and newlines stay.
  public static func normalizeSendText(_ text: String) -> String {
    let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    var out = ""
    for scalar in lines.unicodeScalars {
      switch scalar.value {
      case 0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F, 0x7F: continue
      default: out.unicodeScalars.append(scalar)
      }
    }
    return out
  }

  /// Text in bracketed-paste markers; it must already be normalized.
  public static func bracketedPaste(_ text: String) -> String { pasteStart + text + pasteEnd }

  /// Bytes that put normalized `text` into an input line without submitting it: a bracketed paste when the program
  /// turned bracketed paste on (`ESC[?2004h`); otherwise one line, runs of newlines and tabs (completion) becoming one
  /// space.
  public static func inputLineText(_ text: String, bracketed: Bool) -> String {
    if bracketed { return bracketedPaste(text) }
    var out = ""
    var inRun = false
    for scalar in text.unicodeScalars {
      if scalar == "\n" || scalar == "\t" {
        if !inRun { out += " " }
        inRun = true
      } else {
        out.unicodeScalars.append(scalar)
        inRun = false
      }
    }
    return out
  }

  /// Whether the agent collapses this text into a `[Pasted …]` placeholder when it is pasted.
  public static func becomesPlaceholder(_ text: String, _ kind: AgentKind) -> Bool {
    guard let agent = kind.agent else { return false }
    let p = profile(agent)
    if let over = p.placeholderOverChars, text.utf16.count > over { return true }
    guard let atNewlines = p.placeholderAtNewlines else { return false }
    return text.unicodeScalars.reduce(0) { $1 == "\n" ? $0 + 1 : $0 } >= atNewlines
  }

  /// A short prefix of `line` that sits on one terminal row (the composer never wraps before column ~24): from the
  /// first non-blank character up to two blanks in a row or a tab, at most 20 code points, blanks cut off the end.
  static func linePrefixNeedle(_ line: String) -> String {
    let units = Array(line.utf16)
    let start = units.firstIndex { !JSText.isWhitespace($0) } ?? units.count
    let trimmed = units[start...]
    var end = trimmed.endIndex
    for i in trimmed.indices {
      let unit = trimmed[i]
      let twoBlanks = JSText.isWhitespace(unit) && i + 1 < trimmed.endIndex && JSText.isWhitespace(trimmed[i + 1])
      if unit == 0x09 || twoBlanks {
        end = i
        break
      }
    }
    let head = JSText.string(trimmed[start..<end])
    let prefix = Array(String(String.UnicodeScalarView(head.unicodeScalars.prefix(needleMaxChars))).utf16)
    let last = prefix.lastIndex { !JSText.isWhitespace($0) }
    return last.map { JSText.string(prefix[...$0]) } ?? ""
  }

  /// Needles that prove the pasted text arrived: its visible echo and/or the agent's placeholder.
  public static func echoNeedles(_ text: String, _ kind: AgentKind) -> [String] {
    guard let agent = kind.agent else { return [] }
    var needles: [String] = []
    if !becomesPlaceholder(text, kind) {
      let first = text.jsSplit("\n").first { !JSText.trim($0).isEmpty } ?? ""
      let needle = linePrefixNeedle(first)
      if !needle.isEmpty { needles.append(needle) }
    }
    if let placeholder = profile(agent).placeholderNeedle { needles.append(placeholder) }
    return needles
  }

  /// `/word` with nothing after it: an argument-less slash command.
  public static func isBareSlashCommand(_ text: String) -> Bool {
    let units = Array(text.utf16)
    return units.count >= 2 && units[0] == 0x2F && units.dropFirst().allSatisfy(isCommandUnit)
  }

  /// `/` followed by something other than a blank or another `/`.
  public static func isSlashText(_ text: String) -> Bool {
    let units = Array(text.utf16.prefix(2))
    return units.count == 2 && units[0] == 0x2F && isCommandUnit(units[1])
  }

  private static func isCommandUnit(_ unit: UInt16) -> Bool { unit != 0x2F && !JSText.isWhitespace(unit) }

  // MARK: Planner

  /// A plain shell: write, give the line editor a moment, press Enter (no placeholder, no echo guarantee).
  private static func planShell(_ text: String) -> [SendStep] {
    [.write(text.contains("\n") ? bracketedPaste(text) : text), .delay(ms: shellEnterDelayMs), .write(submitKey)]
  }

  /// Claude `/cmd` text that a paste would turn into a placeholder (which ends command parsing): typed instead.
  private static func planTyped(_ text: String) -> [SendStep] {
    var steps: [SendStep] = []
    let lines = text.jsSplit("\n")
    for (i, line) in lines.enumerated() {
      if i > 0 { steps += [.write(newlineKey), .delay(ms: typedChunkGapMs)] }
      let scalars = Array(line.unicodeScalars)
      for at in stride(from: 0, to: scalars.count, by: typedChunkChars) {
        let chunk = scalars[at..<min(at + typedChunkChars, scalars.count)]
        steps += [.write(String(String.UnicodeScalarView(chunk))), .delay(ms: typedChunkGapMs)]
      }
    }
    // Typed text is echoed 1:1: wait for the start of the LAST line (it is at the start of a row).
    let last = linePrefixNeedle(lines.last ?? "")
    if !last.isEmpty { steps.append(.waitForText(needles: [last], timeoutMs: pasteTimeoutMs(utf8ByteLength(text)))) }
    steps += [.delay(ms: claude.preEnterDelayMs), .write(submitKey)]
    return steps
  }

  /// The byte-level steps that deliver `text` to `kind` and submit it (`planSend`):
  ///  1. normalize; nothing to send -> [];
  ///  2. a shell: plain write + Enter;
  ///  3. a `/` first char is its own keystroke (it opens the slash menu), the rest follows as a paste; an argument-less
  ///     `/cmd` gets a trailing space (Codex then does not fuzzy-run a half-typed name);
  ///  4. the body goes in as a bracketed paste;
  ///  5. wait until the echo or the placeholder is on screen (byte-scaled timeout);
  ///  6. Enter is a separate write, after the agent's pre-Enter delay.
  /// Sending while the agent is busy needs no special plan: both CLIs queue the message.
  public static func planSend(_ raw: String, _ kind: AgentKind) -> [SendStep] {
    let text = normalizeSendText(raw)
    if JSText.trim(text).isEmpty { return [] }
    guard let agent = kind.agent else { return planShell(text) }
    let slash = isSlashText(text)
    // A pasted `/cmd …` that becomes a placeholder reaches Claude's model as `<pasted_content>/cmd …`, not a command.
    if agent == .claude && slash && becomesPlaceholder(text, kind) { return planTyped(text) }
    let body = slash && isBareSlashCommand(text) ? text + " " : text
    var steps: [SendStep]
    if slash && !becomesPlaceholder(body, kind) {
      steps = [.write("/"), .delay(ms: slashKeyGapMs), .write(bracketedPaste(String(body.dropFirst())))]
    } else {
      steps = [.write(bracketedPaste(body))]
    }
    steps.append(.waitForText(needles: echoNeedles(body, kind), timeoutMs: pasteTimeoutMs(utf8ByteLength(body))))
    steps += [.delay(ms: profile(agent).preEnterDelayMs), .write(submitKey)]
    return steps
  }

  // MARK: Refusals

  /// Why nothing may be typed now, or nil (PRD §2: Wavi never sends what the user did not ask for). A startup dialog
  /// swallows the keys; a menu over Claude's or Codex's input line (`LimitResume.resumeScreen`) takes them as a choice
  /// (§6.7: 继续 + Enter there switched Codex's model). A screen without the agent's input line (a shell) is no menu.
  public static func refusal(_ kind: AgentKind?, screen: String) -> SendRefusal? {
    if StartupScreen.detectBlockingDialog(screen) != nil { return .confirmDialog }
    if let kind, kind == .agent(.claude) || kind == .agent(.codex),
      LimitResume.resumeScreen(kind, viewport: screen) == .dialog
    {
      return .choiceMenu
    }
    return nil
  }
}
