// Whether a Codex config.toml sets `sandbox_mode` (src/main/dispatch/leader.ts `setsSandboxMode`, PRD F21 v1.198 ·
// 不改代码): at the top, or in the profile its `profile` key selects. Codex ignores a leader's read-only permission
// profile then, so the new-session panel does not offer Codex as leader. The TS parses the file with smol-toml and,
// when that fails, searches for the key on any line. Here a small TOML reader records which key paths the file
// defines and the `profile` string; what it cannot read (or a key defined twice, which TOML forbids) takes the same
// line search. It reads less than a full TOML parser checks, so a file smol-toml rejects for a finer reason (a bad
// escape, a malformed number or date) is read as valid here: the answer differs only when such a file also has a
// `sandbox_mode` line that is not in effect.

public enum CodexSandboxMode {
  public static func isSet(inConfig toml: String) -> Bool {
    var reader = TomlKeys(toml)
    guard let config = reader.read() else { return lineSearch(toml) }
    if config.paths.contains(["sandbox_mode"]) { return true }
    guard let profile = config.profile else { return false }
    return config.paths.contains(["profiles", profile, "sandbox_mode"])
  }

  /// `$CODEX_HOME/config.toml` when CODEX_HOME is an absolute path, else `<home>/.codex/config.toml` (leader.ts
  /// `codexConfigPath`), normalized as Node's `path.join` does.
  public static func configPath(env: [String: String], home: String) -> String {
    let codexHome = env["CODEX_HOME"].flatMap { $0.jsStarts(with: "/") ? $0 : nil } ?? home + "/.codex"
    return normalize(codexHome + "/config.toml")
  }

  /// `path.normalize` for an absolute POSIX path: no empty or `.` parts, `..` drops the part before it.
  static func normalize(_ path: String) -> String {
    var parts: [Substring] = []
    for part in path.split(separator: "/", omittingEmptySubsequences: true) {
      if part == "." { continue }
      if part == ".." {
        _ = parts.popLast()
      } else {
        parts.append(part)
      }
    }
    return "/" + parts.joined(separator: "/")
  }

  /// `/^\s*sandbox_mode\s*=/m`: JavaScript's `^` with the `m` flag starts after any line terminator, and `\s` spans
  /// line terminators too.
  static func lineSearch(_ toml: String) -> Bool {
    let units = Array(toml.utf16)
    let key = Array("sandbox_mode".utf16)
    for start in units.indices.filter({ $0 == 0 || isLineTerminator(units[$0 - 1]) }) + [units.count] {
      var at = start
      while at < units.count && JSText.isWhitespace(units[at]) { at += 1 }
      guard units[at...].starts(with: key) else { continue }
      at += key.count
      while at < units.count && JSText.isWhitespace(units[at]) { at += 1 }
      if at < units.count && units[at] == 0x3D { return true }
    }
    return false
  }

  private static func isLineTerminator(_ unit: UInt16) -> Bool {
    unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029
  }
}

/// The key paths a TOML document defines (tables and values), and the top-level `profile` string; nil when the text
/// is not TOML this reader understands.
private struct TomlKeys {
  struct Config {
    var paths: Set<[String]> = []
    var profile: String?
  }

  private let s: [UInt16]
  private var i = 0
  private var config = Config()
  /// Values and explicitly opened tables: defining one twice is an error.
  private var defined: Set<[String]> = []

  init(_ text: String) { s = Array(text.utf16) }

  mutating func read() -> Config? {
    var table: [String] = []
    while true {
      skipBlank()
      guard i < s.count else { return config }
      if s[i] == 0x5B {  // [table] or [[array of tables]]
        let array = i + 1 < s.count && s[i + 1] == 0x5B
        i += array ? 2 : 1
        skipSpace()
        guard let key = key() else { return nil }
        skipSpace()
        guard take(0x5D), !array || take(0x5D), endOfLine() else { return nil }
        if !array {
          guard !defined.contains(key) else { return nil }
          defined.insert(key)
        }
        // An array of tables is a list, not a table a profile name could index.
        table = array ? ["[]"] + key : key
        addPath(table)
      } else {
        guard keyValue(prefix: table), endOfLine() else { return nil }
      }
    }
  }

  // MARK: Lines

  private mutating func keyValue(prefix: [String]) -> Bool {
    guard let key = key() else { return false }
    skipSpace()
    guard take(0x3D) else { return false }
    skipSpace()
    let path = prefix + key
    guard !defined.contains(path) else { return false }
    defined.insert(path)
    addPath(path)
    if path == ["profile"], i < s.count, s[i] == 0x22 || s[i] == 0x27 {
      config.profile = string()
      return config.profile != nil
    }
    return value(path: path)
  }

  private mutating func addPath(_ path: [String]) {
    for n in path.indices { config.paths.insert(Array(path.prefix(n + 1))) }
  }

  /// After a value or header: spaces, an optional comment, then a newline or the end.
  private mutating func endOfLine() -> Bool {
    skipSpace()
    if i < s.count && s[i] == 0x23 { skipComment() }
    if i == s.count { return true }
    if s[i] == 0x0A { return true }
    if s[i] == 0x0D && i + 1 < s.count && s[i + 1] == 0x0A { return true }
    return false
  }

  // MARK: Keys

  private mutating func key() -> [String]? {
    var parts: [String] = []
    while true {
      skipSpace()
      guard let part = simpleKey() else { return nil }
      parts.append(part)
      skipSpace()
      guard take(0x2E) else { return parts }
    }
  }

  private mutating func simpleKey() -> String? {
    guard i < s.count else { return nil }
    if s[i] == 0x22 || s[i] == 0x27 {
      if s[i...].starts(with: [s[i], s[i], s[i]]) { return nil }
      return string()
    }
    let start = i
    while i < s.count && (JSCheck.isAlnum(s[i]) || s[i] == 0x5F || s[i] == 0x2D) { i += 1 }
    return i > start ? JSText.string(s[start..<i]) : nil
  }

  // MARK: Values

  private mutating func value(path: [String]) -> Bool {
    guard i < s.count else { return false }
    switch s[i] {
    case 0x22, 0x27: return string() != nil
    case 0x5B: return array(path: path)
    case 0x7B: return inlineTable(path: path)
    default: return scalar()
    }
  }

  /// A number, boolean or date: a run without separators, checked only for being there.
  private mutating func scalar() -> Bool {
    let start = i
    while i < s.count, ![0x2C, 0x5D, 0x7D, 0x23, 0x0A, 0x0D].contains(s[i]) {
      if s[i] == 0x20 || s[i] == 0x09 {
        // A date and a time may be separated by one space; anything else after a space ends the value.
        let next = i + 1 < s.count ? s[i + 1] : 0
        guard i > start, JSCheck.isDigit(s[i - 1]), JSCheck.isDigit(next), s[i] == 0x20 else { break }
      }
      i += 1
    }
    return i > start
  }

  private mutating func array(path: [String]) -> Bool {
    i += 1
    while true {
      skipBlank()
      guard i < s.count else { return false }
      if take(0x5D) { return true }
      // Tables inside an array are list items, not keys of the enclosing table.
      guard value(path: ["[]"] + path) else { return false }
      skipBlank()
      if take(0x2C) { continue }
      return take(0x5D)
    }
  }

  private mutating func inlineTable(path: [String]) -> Bool {
    i += 1
    skipSpace()
    if take(0x7D) { return true }
    while true {
      skipBlank()
      guard keyValue(prefix: path) else { return false }
      skipBlank()
      if take(0x2C) { continue }
      return take(0x7D)
    }
  }

  /// A basic, literal or multi-line string; its text (escapes read) or nil when it does not end.
  private mutating func string() -> String? {
    let quote = s[i]
    let multi = s[i...].starts(with: [quote, quote, quote])
    i += multi ? 3 : 1
    // A newline right after a multi-line string's opening quotes is not part of it.
    if multi && s[i...].starts(with: [0x0D, 0x0A]) {
      i += 2
    } else if multi && i < s.count && s[i] == 0x0A {
      i += 1
    }
    var out: [UInt16] = []
    while i < s.count {
      let unit = s[i]
      if multi ? s[i...].starts(with: [quote, quote, quote]) : unit == quote {
        guard multi else {
          i += 1
          return JSText.string(out)
        }
        // Up to two quotes right before the closing three belong to the text.
        var run = 0
        while i + run < s.count && s[i + run] == quote { run += 1 }
        guard run <= 5 else { return nil }
        out.append(contentsOf: repeatElement(quote, count: run - 3))
        i += run
        return JSText.string(out)
      }
      if !multi && (unit == 0x0A || unit == 0x0D) { return nil }
      if quote == 0x22 && unit == 0x5C {
        i += 1
        guard i < s.count else { return nil }
        switch s[i] {
        case 0x22: out.append(0x22)
        case 0x5C: out.append(0x5C)
        case 0x6E: out.append(0x0A)
        case 0x74: out.append(0x09)
        case 0x72: out.append(0x0D)
        case 0x62: out.append(0x08)
        case 0x66: out.append(0x0C)
        case 0x65: out.append(0x1B)
        case 0x75, 0x55:
          let count = s[i] == 0x75 ? 4 : 8
          guard i + count < s.count, let code = UInt32(JSText.string(s[(i + 1)...(i + count)]), radix: 16),
            let scalar = Unicode.Scalar(code)
          else { return nil }
          out.append(contentsOf: String(Character(scalar)).utf16)
          i += count
        case 0x0A, 0x0D, 0x20, 0x09:
          // In a multi-line string, a line-ending backslash trims the whitespace and newlines after it.
          guard multi else { return nil }
          while i < s.count && [0x20, 0x09, 0x0A, 0x0D].contains(s[i]) { i += 1 }
          continue
        default:
          return nil
        }
        i += 1
        continue
      }
      out.append(unit)
      i += 1
    }
    return nil
  }

  // MARK: Blanks

  private mutating func take(_ unit: UInt16) -> Bool {
    guard i < s.count, s[i] == unit else { return false }
    i += 1
    return true
  }

  private mutating func skipSpace() {
    while i < s.count && (s[i] == 0x20 || s[i] == 0x09) { i += 1 }
  }

  private mutating func skipComment() {
    while i < s.count && s[i] != 0x0A { i += 1 }
  }

  /// Spaces, newlines and comments.
  private mutating func skipBlank() {
    while i < s.count {
      if s[i] == 0x20 || s[i] == 0x09 || s[i] == 0x0A || s[i] == 0x0D {
        i += 1
      } else if s[i] == 0x23 {
        skipComment()
      } else {
        return
      }
    }
  }
}
