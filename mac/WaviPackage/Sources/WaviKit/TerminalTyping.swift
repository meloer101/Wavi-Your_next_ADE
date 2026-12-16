// When the user last typed into each terminal, and whether they typed since their last Enter (PRD F21: Wavi types into
// a session only when nobody is typing there and no draft may be in its input line), the port of
// src/renderer/terminal/typing.ts. Only keyboard input counts: mouse and focus reports are the terminal's own. Wavi's
// own sends bypass this. Replayed by Tests/WaviKitTests/TerminalTypingTests.swift (typing.test.ts's cases).
import Foundation

public struct TerminalTyping: Sendable {
  private struct Entry: Sendable {
    var at: Double?
    var draft = false
  }

  private var entries: [String: Entry] = [:]
  /// When the user last submitted a line in each terminal: a leader's turn they started is theirs (PRD F21 v1.198).
  private var submits: [String: Double] = [:]
  /// The last character of each terminal's input, for an Enter that comes in the next chunk.
  private var lastChar: [String: Unicode.Scalar] = [:]

  public init() {}

  /// Keys the user typed into `id`'s terminal (`noteInput`).
  public mutating func noteInput(_ id: String, _ data: String, now: Double) {
    let scalars = Array(data.unicodeScalars)
    guard !scalars.isEmpty, !Self.notTyping(scalars) else { return }
    let last = Self.lastSubmit(scalars, before: lastChar[id])
    lastChar[id] = scalars.last
    let after = last.map { Array(scalars[($0 + 1)...]) } ?? scalars
    // Ctrl+C / Ctrl+U clear the input line in the agents' TUIs; escape sequences alone (arrows) leave it as it was.
    let cleared = after.contains { $0 == "\u{03}" || $0 == "\u{15}" }
    let before = entries[id]?.draft ?? false
    let draft = cleared ? false : Self.hasText(after) ? true : last != nil ? false : before
    entries[id] = Entry(at: now, draft: draft)
    // A line sent: Enter after text (an Enter alone answers a menu or does nothing).
    if let last, before || Self.hasText(Array(scalars[..<last])) { submits[id] = now }
  }

  /// The user sent a line to this session from outside its terminal (the phone, 总览's batch send, a button): their
  /// turn, not a report's (PRD F21 v1.198). Only `lastSubmitIn`; a leader's `wavi tell` is answered in its terminal.
  public mutating func noteUserLine(_ id: String, now: Double) { submits[id] = now }

  /// When the user last submitted a line to this terminal, or nil.
  public func lastSubmitIn(_ id: String) -> Double? { submits[id] }

  /// Wavi put text into the input line without Enter (插入路径, a slash command, attachments): a draft like the user's.
  public mutating func noteInserted(_ id: String, now: Double) { entries[id] = Entry(at: now, draft: true) }

  public func typingIn(_ id: String) -> (lastKeyAt: Double?, draft: Bool) {
    (entries[id]?.at, entries[id]?.draft ?? false)
  }

  /// The terminal closed (typing.ts `pruneTyping` for one session).
  public mutating func forget(_ id: String) {
    entries[id] = nil
    lastChar[id] = nil
    submits[id] = nil
  }

  /// `NOT_TYPING`: nothing but mouse reports (SGR `ESC [ < … M|m`, X10 `ESC [ M` and three bytes) and focus in / out.
  static func notTyping(_ s: [Unicode.Scalar]) -> Bool {
    var i = 0
    while i < s.count {
      guard s[i] == "\u{1B}", i + 2 < s.count, s[i + 1] == "[" else { return false }
      let c = s[i + 2]
      if c == "I" || c == "O" {
        i += 3
      } else if c == "M" {
        guard i + 6 <= s.count else { return false }
        i += 6
      } else if c == "<" {
        var j = i + 3
        while j < s.count, s[j] == ";" || ("0"..."9").contains(s[j]) { j += 1 }
        guard j > i + 3, j < s.count, s[j] == "M" || s[j] == "m" else { return false }
        i = j + 1
      } else {
        return false
      }
    }
    return true
  }

  /// The last Enter that submits: not Option+Enter (`ESC CR`) nor `\` + Enter, which the agents' TUIs take as a newline.
  static func lastSubmit(_ s: [Unicode.Scalar], before: Unicode.Scalar?) -> Int? {
    var i = s.lastIndex(of: "\r")
    while let at = i {
      let prev = at > 0 ? s[at - 1] : before
      if prev != "\u{1B}" && prev != "\\" { return at }
      if at == 0 { break }
      i = s[..<at].lastIndex(of: "\r")
    }
    return nil
  }

  /// Printable text apart from escape sequences (`ESC [ … letter or ~`, `ESC O letter`, `ESC` and one character).
  static func hasText(_ s: [Unicode.Scalar]) -> Bool {
    var i = 0
    while i < s.count {
      if s[i] == "\u{1B}" {
        if i + 1 < s.count, s[i + 1] == "[" {
          var j = i + 2
          while j < s.count, s[j] == ";" || s[j] == "?" || ("0"..."9").contains(s[j]) { j += 1 }
          if j < s.count, Self.isFinal(s[j]) {
            i = j + 1
            continue
          }
        }
        if i + 2 < s.count, s[i + 1] == "O", Self.isLetter(s[i + 2]) {
          i += 3
          continue
        }
        // `ESC` and whatever one character follows it; a lone ESC at the end is a control character.
        i += i + 1 < s.count ? 2 : 1
        continue
      }
      if s[i].value > 0x1F && s[i].value != 0x7F { return true }
      i += 1
    }
    return false
  }

  private static func isLetter(_ c: Unicode.Scalar) -> Bool { ("A"..."Z").contains(c) || ("a"..."z").contains(c) }
  private static func isFinal(_ c: Unicode.Scalar) -> Bool { isLetter(c) || c == "~" }
}
