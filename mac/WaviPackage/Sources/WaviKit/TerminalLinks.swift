// Links in terminal output (PRD F17; port of src/renderer/terminal/links.ts and file-links.ts): plain-text http(s)
// URLs and path-looking runs of text (`src/app.ts`, `src/app.ts:42:5`, `./docs/PRD.md`, `src/a.ts(42,5)`, absolute
// paths). This only finds them in a line; which paths are files of the session's worktree is the caller's to check
// (WorktreeFileService.resolveFileLinks), and only those become links. Positions are UTF-16 offsets into the line, as
// the TS's are. The TS patterns use lookbehind and `\p{Script=…}`, which JSRegex does not cover: they run here on ICU
// (NSRegularExpression), with JavaScript's `\s`, `.`, `\d` and `$` spelled out so the results are the TS's.
// Replayed against Vectors/terminal-links.json (src/renderer/terminal/terminal-links.vectors.test.ts).
import Foundation

public enum TerminalLinks {
  /// A path-looking run of text in a line; `start` / `end` cover the path and its line suffix.
  public struct PathCandidate: Equatable, Sendable {
    public var start: Int
    public var end: Int
    /// As printed, without the line suffix (relative to the worktree, or absolute).
    public var path: String
    public var line: Int?
    public var column: Int?

    public init(start: Int, end: Int, path: String, line: Int?, column: Int?) {
      self.start = start
      self.end = end
      self.path = path
      self.line = line
      self.column = column
    }
  }

  /// A plain-text URL in a line, as printed.
  public struct UrlMatch: Equatable, Sendable {
    public var start: Int
    public var end: Int
    public var text: String
  }

  /// URLs longer than this are not opened.
  static let maxUrlLength = 8192
  /// Longer runs are not paths an agent prints.
  static let maxPathLength = 1024
  /// Candidates checked per line, so a wall of text costs one bounded check.
  public static let maxCandidatesPerLine = 32

  // JavaScript's `\s` (WhiteSpace and LineTerminator).
  private static let space =
    #"\t\n\x{0B}\f\r \x{A0}\x{1680}\x{2000}-\x{200A}\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}"#
  // Characters that end a URL besides the ASCII ones: CJK text and punctuation, general punctuation, arrows, box
  // drawing and the symbols agents' TUIs draw (links.ts NOT_URL).
  private static let notUrl =
    #"\x{1100}-\x{11FF}\x{2000}-\x{206F}\x{2190}-\x{23FF}\x{2500}-\x{27BF}\x{2E80}-\x{33FF}\x{3400}-\x{4DBF}"#
    + #"\x{4E00}-\x{9FFF}\x{A960}-\x{A97F}\x{AC00}-\x{D7FF}\x{F900}-\x{FAFF}\x{FE30}-\x{FE4F}\x{FF00}-\x{FFEF}"#
    + #"\x{20000}-\x{3FFFD}"#
  private static let stop = space + #""'\x{60}<>\{\}|\\\^"# + notUrl
  private static let urlChar = #"[^"# + stop + #"\(\)!\*]"#
  private static let urlLast = #"[^"# + stop + #"\(\):,\.!\?~\[\]]"#
  private static let urlParens = #"\("# + urlChar + #"*\)"#
  /// links.ts URL_PATTERN: the web-links addon's pattern, a balanced pair of parentheses kept in the URL.
  private static let url = regex(
    #"(?:https?|HTTPS?)://(?:"# + urlChar + "|" + urlParens + ")*(?:" + urlLast + "|" + urlParens + ")")

  // Characters that end a path as printed (file-links.ts DELIMITERS).
  private static let delimiters =
    space + #"'"\x{60}\(\)\[\]\{\}<>,;|=\x{2026}\x{2190}-\x{23FF}\x{2500}-\x{25FF}\x{3000}-\x{303F}"#
    + #"\x{FF01}-\x{FF0F}\x{FF1A}-\x{FF20}\x{FF3B}-\x{FF40}\x{FF5B}-\x{FF65}"#
  private static let run = regex("[^" + delimiters + #"]+(?:\(([0-9]+)(?:,([0-9]+))?\))?"#)
  private static let paren = regex(#"\(([0-9]+)(?:,([0-9]+))?\)\z"#)
  private static let trailingPunctuation = regex(#"[\.:!\?]+\z"#)
  private static let cjk = #"\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}\x{3005}\x{30FC}"#
  private static let gluedBefore = regex("^[" + cjk + "]+(?=[^" + cjk + "/])")
  private static let gluedAfter = regex("(?<=[^" + cjk + "/])[" + cjk + #"]+\z"#)
  private static let lineSuffix = regex(
    #"^([^\n\r\x{2028}\x{2029}]*?)(?::([0-9]+)(?::([0-9]+))?|#L([0-9]+))\z"#)
  private static let extensionTail = regex(#"\.[A-Za-z0-9]{1,12}\z"#)
  private static let letter = regex(#"\p{L}"#)
  private static let trailingSlashes = regex(#"/+\z"#)

  private static func regex(_ pattern: String) -> NSRegularExpression {
    // The patterns are constants: a failure is a programmer error the tests catch.
    try! NSRegularExpression(pattern: pattern)
  }

  // MARK: - URLs

  /// Every plain-text URL in `line`, in order (URL_PATTERN with the `g` flag).
  public static func urls(in line: String) -> [UrlMatch] {
    let text = line as NSString
    return url.matches(in: line, range: NSRange(location: 0, length: text.length)).map {
      UrlMatch(start: $0.range.location, end: NSMaxRange($0.range), text: text.substring(with: $0.range))
    }
  }

  /// The URL to open, normalized; nil for anything but http(s) (`openableUrl`; the worktree's `wavi-file:` pages too,
  /// as `isAllowedUrl` allows them).
  public static func openableUrl(_ text: String) -> String? {
    let value = JSText.trim(text)
    guard !value.isEmpty, value.utf16.count <= maxUrlLength, BrowserRules.isAllowedUrl(value) else { return nil }
    return WebURL.parse(value)?.href
  }

  // MARK: - Paths

  /// Path-looking runs in a line, in order (`findPathCandidates`). A run with CJK prose glued to it
  /// (`修改了src/app.ts中的函数`) is followed by the same run without that prose, overlapping it; the run itself goes
  /// first, so it wins when both name a file (`resolved`).
  public static func pathCandidates(in line: String) -> [PathCandidate] {
    let text = line as NSString
    var out: [PathCandidate] = []
    func add(_ candidate: PathCandidate?) {
      if let candidate, out.count < maxCandidatesPerLine { out.append(candidate) }
    }
    for match in run.matches(in: line, range: NSRange(location: 0, length: text.length)) {
      if out.count >= maxCandidatesPerLine { break }
      let runText = text.substring(with: match.range)
      add(parseRun(runText, match.range.location))
      let runString = runText as NSString
      let before = first(gluedBefore, runText)?.range.length ?? 0
      var unglued = runString.substring(from: before)
      if let after = first(gluedAfter, unglued) {
        unglued = (unglued as NSString).substring(to: after.range.location)
      }
      let length = (unglued as NSString).length
      if length < runString.length && length > 0 { add(parseRun(unglued, match.range.location + before)) }
    }
    return out
  }

  /// The candidates the caller confirmed as files (`resolved[i]` for `candidates[i]`), in order, each with its file;
  /// a candidate overlapping one taken before it is left out, so a run and its unglued form never both become links
  /// (`resolvedCandidates`).
  public static func resolved(_ candidates: [PathCandidate], _ resolved: [String?]) -> [(
    candidate: PathCandidate, path: String
  )] {
    var out: [(candidate: PathCandidate, path: String)] = []
    for (index, candidate) in candidates.enumerated() {
      guard index < resolved.count, let path = resolved[index], !path.isEmpty,
        !out.contains(where: { candidate.start < $0.candidate.end && $0.candidate.start < candidate.end })
      else { continue }
      out.append((candidate, path))
    }
    return out
  }

  /// The hover hint's first line for a path link: `path`, `path:line`, `path:line:column` (`pathLabel`).
  public static func pathLabel(_ path: String, line: Int?, column: Int?) -> String {
    guard let line else { return path }
    return "\(path):\(line)" + (column.map { ":\($0)" } ?? "")
  }

  private static func parseRun(_ run: String, _ index: Int) -> PathCandidate? {
    var start = index
    var body = run
    var line: Int?
    var column: Int?
    // `src/a.ts(42,5)` (tsc and friends): the link runs to the closing parenthesis.
    let parenMatch = first(paren, body)
    if let match = parenMatch {
      let ns = body as NSString
      line = number(ns, match.range(at: 1))
      column = number(ns, match.range(at: 2))
      body = ns.substring(to: match.range.location)
    }
    // `@src/a.ts` is how agents mention files.
    if body.hasPrefix("@") {
      body = (body as NSString).substring(from: 1)
      start += 1
    }
    body = replaced(trailingPunctuation, body)
    let end = parenMatch != nil ? index + (run as NSString).length : start + (body as NSString).length
    if parenMatch == nil, let suffix = first(lineSuffix, body) {
      let ns = body as NSString
      let lineRange = suffix.range(at: 2).location != NSNotFound ? suffix.range(at: 2) : suffix.range(at: 4)
      line = number(ns, lineRange)
      column = number(ns, suffix.range(at: 3))
      body = ns.substring(with: suffix.range(at: 1))
    }
    let path = replaced(trailingSlashes, body)
    guard looksLikePath(path) else { return nil }
    let kept = line.flatMap { $0 > 0 ? $0 : nil }
    return PathCandidate(
      start: start, end: end, path: path, line: kept, column: kept != nil ? column.flatMap { $0 > 0 ? $0 : nil } : nil)
  }

  private static func looksLikePath(_ path: String) -> Bool {
    let length = (path as NSString).length
    if length == 0 || length > maxPathLength { return false }
    // URLs are the URL detection's; a colon left over is `scheme:` or `error:`, not a macOS path.
    if path.contains(":") { return false }
    if first(letter, path) == nil { return false }
    if path.components(separatedBy: "/").allSatisfy({ $0.isEmpty || $0 == "." || $0 == ".." }) { return false }
    return path.contains("/") || first(extensionTail, path) != nil
  }

  private static func first(_ regex: NSRegularExpression, _ text: String) -> NSTextCheckingResult? {
    regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
  }

  private static func replaced(_ regex: NSRegularExpression, _ text: String) -> String {
    guard let match = first(regex, text) else { return text }
    return (text as NSString).replacingCharacters(in: match.range, with: "")
  }

  /// `Number(digits)` for a group that took part; nil otherwise.
  private static func number(_ text: NSString, _ range: NSRange) -> Int? {
    guard range.location != NSNotFound else { return nil }
    return Int(text.substring(with: range)) ?? Int.max
  }

  // MARK: - Cells

  /// One cell of a terminal row: its text ("" for an empty cell) and width (0 for the second half of a wide
  /// character).
  public struct Cell: Equatable, Sendable {
    public var chars: String
    public var width: Int

    public init(chars: String, width: Int) {
      self.chars = chars
      self.width = width
    }
  }

  /// The text of a run of cells and, for every UTF-16 index of it, the cell it sits in (wide characters take two
  /// cells; empty cells read as spaces); `cells[text.utf16.count]` is the total cell count (`cellText`).
  public static func cellText(_ cells: [Cell]) -> (text: String, cells: [Int]) {
    var text = ""
    var at: [Int] = []
    var offset = 0
    for cell in cells where cell.width != 0 {
      let chars = cell.chars.isEmpty ? " " : cell.chars
      text += chars
      at += Array(repeating: offset, count: chars.utf16.count)
      offset += cell.width
    }
    at.append(offset)
    return (text, at)
  }
}
