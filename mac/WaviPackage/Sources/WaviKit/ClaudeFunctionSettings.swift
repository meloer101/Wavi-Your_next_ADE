// A user's own `claude` shell function that passes `--settings` (PRD §6.2, §6.6): Claude Code takes only the last
// `--settings` of a command line (2.1.348), so a function that adds its own after the call's arguments would replace
// Wavi's hooks-only file, and one that adds it before them would lose the user's file to ours. Wavi reads the function
// from the login shell once per run, merges the user's settings with its hooks into one file and passes that, calling
// the CLI with `command` when the function's `--settings` comes last. Aliases need nothing: the launch line quotes the
// word `claude`, and a quoted word is never alias-expanded. Pure: the probe's output and the files come from the caller.
import Foundation

public struct ClaudeFunctionSettings: Equatable, Sendable {
  /// The `--settings` argument as the function writes it, unquoted: a path or inline JSON.
  public var value: String
  /// It comes after the call's own arguments (`"$@"`, `$*`, fish's `$argv`): it would win over Wavi's.
  public var afterArguments: Bool

  public init(value: String, afterArguments: Bool) {
    self.value = value
    self.afterArguments = afterArguments
  }

  /// What `value` names.
  public enum Source: Equatable, Sendable {
    case inline(String)
    case file(String)
  }

  static let begin = "__WAVI_CLAUDE_FUNCTION__"
  static let end = "__WAVI_CLAUDE_FUNCTION_END__"

  /// The `-c` script that prints the login shell's `claude` function between markers (rc files may print around it).
  public static func probeScript(fish: Bool) -> String {
    let show = fish ? "functions claude 2>/dev/null" : "{ functions claude || declare -f claude; } 2>/dev/null"
    return "printf '%s\\n' \(begin); \(show); printf '%s\\n' \(end)"
  }

  /// The function's `--settings`, the last one when it has several; nil without a function or without the flag.
  public static func find(probeOutput: String) -> ClaudeFunctionSettings? {
    guard let start = probeOutput.range(of: begin + "\n"),
      let stop = probeOutput.range(of: end, range: start.upperBound..<probeOutput.endIndex)
    else { return nil }
    let words = shellWords(String(probeOutput[start.upperBound..<stop.lowerBound]))
    var found: (value: String, at: Int)?
    for (i, word) in words.enumerated() {
      if word == "--settings", i + 1 < words.count {
        found = (words[i + 1], i)
      } else if word.hasPrefix("--settings=") {
        found = (String(word.dropFirst("--settings=".count)), i)
      }
    }
    guard let found, !found.value.isEmpty else { return nil }
    let arguments = words.firstIndex { ["$@", "$*", "$argv", "${@}", "${*}"].contains($0) }
    return ClaudeFunctionSettings(value: found.value, afterArguments: arguments.map { $0 < found.at } ?? false)
  }

  /// The words of shell source as the shell would split them, with quotes removed and nothing expanded: enough to find
  /// a flag and its argument in a function body (`;`, braces and newlines separate words too).
  static func shellWords(_ text: String) -> [String] {
    var words: [String] = []
    var word = ""
    var inWord = false
    var quote: Character?
    var escaped = false
    for c in text {
      if escaped {
        word.append(c)
        escaped = false
        continue
      }
      if let open = quote {
        if c == open {
          quote = nil
        } else if c == "\\" && open == "\"" {
          escaped = true
        } else {
          word.append(c)
        }
        continue
      }
      switch c {
      case "'", "\"":
        quote = c
        inWord = true
      case "\\":
        escaped = true
        inWord = true
      case " ", "\t", "\n", ";", "{", "}", "(", ")", "|", "&":
        if inWord { words.append(word) }
        word = ""
        inWord = false
      default:
        word.append(c)
        inWord = true
      }
    }
    if inWord { words.append(word) }
    return words
  }

  /// What the value names: inline JSON, or a file (`~` and `$HOME` resolved, a relative path against `cwd`); nil when
  /// it needs anything else the shell would expand.
  public func source(home: String, cwd: String) -> Source? {
    let trimmed = value.trimmingCharacters(in: .whitespaces)
    if trimmed.hasPrefix("{") { return .inline(trimmed) }
    var path = trimmed
    for prefix in ["~/", "$HOME/", "${HOME}/"] where path.hasPrefix(prefix) {
      path = home + "/" + path.dropFirst(prefix.count)
    }
    if path.contains("$") || path.contains("`") || path.hasPrefix("~") { return nil }
    if !path.hasPrefix("/") { path = cwd + "/" + path }
    return .file(path)
  }

  /// The user's settings with Wavi's hooks in: every key of theirs, each hook event's list with ours after theirs,
  /// `permissions.allow` with ours added; Wavi's statusLine relay (it runs theirs, `statusLine`) and its other keys.
  public static func merge(user: JSONObject, ours: JSONObject) -> JSONObject {
    var out = user
    for (key, value) in ours.entries {
      switch (key, out[key], value) {
      case ("hooks", .object(var theirs)?, .object(let mine)):
        for (event, list) in mine.entries {
          if case .array(let existing)? = theirs[event], case .array(let added) = list {
            theirs[event] = .array(existing + added)
          } else {
            theirs[event] = list
          }
        }
        out[key] = .object(theirs)
      case ("permissions", .object(var theirs)?, .object(let mine)):
        if case .array(let allow)? = theirs["allow"], case .array(let added)? = mine["allow"] {
          theirs["allow"] = .array(allow + added.filter { !allow.contains($0) })
        } else if theirs["allow"] == nil {
          theirs["allow"] = mine["allow"]
        }
        out[key] = .object(theirs)
      default:
        out[key] = value
      }
    }
    return out
  }

  /// The user's own statusLine command from their settings, which our relay runs (`TR_USER_STATUSLINE`).
  public static func statusLine(_ user: JSONObject) -> String? {
    guard case .object(let line)? = user["statusLine"], line["type"] == .string("command"),
      case .string(let command)? = line["command"]
    else { return nil }
    let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}
