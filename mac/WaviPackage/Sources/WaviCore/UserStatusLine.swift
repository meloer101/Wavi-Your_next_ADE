// The user's own Claude statusLine command, so our relay (resources/hooks/tr-statusline.sh) can chain it (PRD F11: never
// replace it). Port of src/main/hooks/user-statusline.ts. Read-only: the user's settings files are parsed, never
// written (PRD §6.2). Resolved per launch from the session's directory, in Claude's precedence order (highest first).
import Foundation
import WaviKit

enum UserStatusLine {
  /// Our own relay must never be chained into itself (a user who copied our settings would loop).
  static let ownRelay = "tr-statusline.sh"
  /// A statusLine command longer than this (UTF-16 units) is not one we pass on in the environment.
  static let maxCommand = 16 * 1024

  static func join(_ base: String, _ parts: String...) -> String {
    parts.reduce(base) { ($0 as NSString).appendingPathComponent($1) }
  }

  static func expandHome(_ path: String, home: String) -> String {
    if path == "~" { return home }
    return path.hasPrefix("~/") ? join(home, String(path.dropFirst(2))) : path
  }

  /// The settings files that may define `statusLine`, highest precedence first.
  static func candidates(cwd: String, home: String, configDir: String?) -> [String] {
    let cwd = expandHome(cwd, home: home)
    let config = configDir.flatMap { $0.hasPrefix("/") ? $0 : nil } ?? join(home, ".claude")
    let project =
      cwd.hasPrefix("/") ? [join(cwd, ".claude", "settings.local.json"), join(cwd, ".claude", "settings.json")] : []
    return project + [join(config, "settings.json")]
  }

  /// The statusLine command Claude would run for this directory without us, or nil. The first file that defines
  /// `statusLine` decides, as in Claude's own merge (a scalar setting from a higher source wins whole).
  static func resolve(cwd: String, home: String, configDir: String?, readFile: (String) -> String?) -> String? {
    for path in candidates(cwd: cwd, home: home, configDir: configDir) {
      guard let raw = readFile(path), case .object(let parsed)? = JSONValue.parse(raw),
        let statusLine = parsed["statusLine"]
      else { continue }
      guard case .object(let line) = statusLine, line["type"] == .string("command"),
        case .string(let command)? = line["command"]
      else { return nil }
      return accept(command)
    }
    return nil
  }

  /// A statusLine command our relay may run: trimmed, not empty, not too long, not our own relay.
  static func accept(_ command: String) -> String? {
    let trimmed = command.trimmingCharacters(in: jsWhitespace)
    if trimmed.isEmpty || trimmed.utf16.count > maxCommand || trimmed.contains(ownRelay) || trimmed.contains("\0") {
      return nil
    }
    return trimmed
  }

  /// What JavaScript's `trim()` removes.
  static let jsWhitespace = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))

  /// For the PTY environment: the user's statusLine for `cwd`, or "" (the relay then prints nothing).
  static func command(cwd: String, home: String, environment: [String: String]) -> String {
    resolve(cwd: cwd, home: home, configDir: environment["CLAUDE_CONFIG_DIR"]) {
      try? String(contentsOfFile: $0, encoding: .utf8)
    } ?? ""
  }
}
