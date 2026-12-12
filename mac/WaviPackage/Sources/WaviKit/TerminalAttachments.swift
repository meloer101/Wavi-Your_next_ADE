// Files into a running CLI session (PRD F19; port of src/renderer/terminal/attachments.ts and the input-line text of
// src/shared/send-protocol.ts): dropped on the terminal, pasted (a pasted picture is saved to a file first) or picked
// with the session toolbar's paperclip, they go in as shell-escaped paths, the way a terminal does it. The agent turns
// image paths into attachments itself (PRD §6.9):
// - Claude: one paste of several space-separated paths makes each image an `[Image #N]`; separate pastes race its
//   asynchronous image reading, so it gets everything in one paste, the space inside it.
// - Codex: only a paste that is exactly one path becomes an image, so each path is its own paste, a space typed after.
// - A shell, or any other agent, gets one paste like Terminal.app, a space typed after.
// 文件 view's 插入路径到终端 types `@<path> ` (`@<path>/ ` for a folder). Replayed against Vectors/terminal-links.json
// (src/renderer/terminal/terminal-links.vectors.test.ts).
import Foundation

public enum TerminalAttachments {
  static let pasteStart = "\u{1b}[200~"
  static let pasteEnd = "\u{1b}[201~"

  /// Backslash-escapes a path for a shell command line, as Terminal.app does for a dropped file (`shellEscapePath`):
  /// letters, digits, `_-./:@%+=,` and every character from U+0080 to U+FFFF stay; anything else (a space, quotes,
  /// shell syntax, and characters past U+FFFF such as emoji) gets a backslash.
  public static func shellEscapePath(_ path: String) -> String {
    var out = ""
    for scalar in path.unicodeScalars {
      if literal(scalar) {
        out.unicodeScalars.append(scalar)
      } else {
        out += "\\"
        out.unicodeScalars.append(scalar)
      }
    }
    return out
  }

  private static func literal(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x80...0xFFFF: true
    default: "_-./:@%+=,".unicodeScalars.contains(scalar)
    }
  }

  /// A path that can go on a command line: absolute, and no control characters (a newline would end the line).
  public static func insertablePath(_ path: String) -> Bool {
    path.hasPrefix("/") && !path.unicodeScalars.contains { $0.value <= 0x1F || $0.value == 0x7F }
  }

  /// How a session's program takes pasted paths.
  public enum Style: Equatable, Sendable {
    case claude, codex, other

    /// `claudeOrCodex(kind)`: Claude and Codex read pasted image paths their own way; every other agent and a shell
    /// get Terminal.app's one paste.
    public init(_ kind: AgentKind?) {
      switch kind {
      case .agent(.claude): self = .claude
      case .agent(.codex): self = .codex
      default: self = .other
      }
    }
  }

  /// What to write to the PTY for `paths` (`attachmentInput`): the input-line text (bracketed pastes when the program
  /// turned bracketed paste on) with a space after, ready to keep typing. Empty when no path is usable.
  public static func input(_ paths: [String], style: Style, bracketed: Bool) -> String {
    let words = paths.filter(insertablePath).map(shellEscapePath)
    if words.isEmpty { return "" }
    switch style {
    case .codex: return words.map { inputLineText($0, bracketed: bracketed) }.joined(separator: " ") + " "
    // Claude places its images asynchronously: a space typed after the paste would land before them.
    case .claude: return inputLineText(words.joined(separator: " ") + " ", bracketed: bracketed)
    case .other: return inputLineText(words.joined(separator: " "), bracketed: bracketed) + " "
    }
  }

  /// 插入路径到终端 (files/actions.ts `insertPath` through session-io.ts `insertIntoTerminal`): `@<path> `, a folder
  /// with a slash, as typed text; "" when nothing is left after normalizing.
  public static func pathInput(_ path: String, dir: Bool, bracketed: Bool) -> String {
    let body = normalizeSendText(pathText(path, dir: dir))
    return body.isEmpty ? "" : inputLineText(body, bracketed: bracketed)
  }

  /// The text 插入路径到终端 puts in a GUI session's composer (before the input-line wrapping).
  public static func pathText(_ path: String, dir: Bool) -> String { "@\(path)\(dir ? "/" : "") " }

  /// `normalizeSendText`: CRLF and CR become LF; control characters other than tab and LF are dropped.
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

  /// `inputLineText`: inside bracketed-paste markers when the program turned them on; otherwise one line, runs of
  /// newlines and tabs (completion) becoming one space, nothing submitted.
  public static func inputLineText(_ text: String, bracketed: Bool) -> String {
    if bracketed { return pasteStart + text + pasteEnd }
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

  /// A file macOS hands over for one drag only (⌃⇧⌘4's floating thumbnail): `…/TemporaryItems/NSIRD_<app>_…/`, readable
  /// only by the app that took the drop, so it is copied before its path goes in (`isDragTempPath`).
  public static func isDragTempPath(_ path: String) -> Bool {
    guard let range = path.range(of: "/TemporaryItems/NSIRD_") else { return false }
    let rest = path[range.upperBound...]
    guard let slash = rest.firstIndex(of: "/") else { return false }
    return slash > rest.startIndex
  }

  /// The file extension a pasted picture is saved with, by MIME type; nil for types the agents do not read.
  public static func imageExtension(_ mime: String) -> String? {
    ["image/png": "png", "image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp"][mime.lowercased()]
  }
}
