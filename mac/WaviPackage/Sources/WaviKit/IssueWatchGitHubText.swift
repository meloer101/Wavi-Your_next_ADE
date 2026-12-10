// The pure helpers 自动领取 (PRD F26) needs from other TS modules, ported here only for it: gh's text (src/shared/
// pull-requests.ts `stripControl`, `isRateLimited`, `isSignedOut`, `repoFromRemoteUrl`, `ghResolvedRemote`; src/main/
// pull-requests.ts `ghLoggedInHosts`; src/main/git/run.ts `lastLines`), the label timeline read in src/main/issue-
// watch/github.ts, and the captured script's shell (src/shared/script-launch.ts `runShellArgs`, `appendScriptOutput`).
// TODO(N2): switch to the pull-request / gh port's shared versions once it lands and drop these copies. Every regular
// expression is matched on UTF-16 units, as JavaScript does without the `u` flag. Replayed against
// Vectors/issue-watch.json and Vectors/issue-watch-github.json.
import Foundation

public enum IssueWatchGitHubText {
  /// JavaScript's `trim()` (its white space set), for the gh and git output WaviCore reads.
  public static func trim(_ text: String) -> String { JSText.trim(text) }

  // MARK: gh's output

  /// C0 and C1 control characters (newline aside) → a space, after CSI / OSC escape sequences are removed whole.
  public static func stripControl(_ text: String) -> String {
    let u = Array(text.utf16)
    var out: [UInt16] = []
    out.reserveCapacity(u.count)
    var i = 0
    while i < u.count {
      if u[i] == 0x1B, let end = escapeEnd(u, i) {
        i = end
        continue
      }
      let c = u[i]
      out.append((c <= 0x09) || (0x0B...0x1F).contains(c) || (0x7F...0x9F).contains(c) ? 0x20 : c)
      i += 1
    }
    return JSText.string(out)
  }

  /// Where the escape sequence starting at `i` ends (`ESCAPES` in pull-requests.ts), or nil when none matches there.
  static func escapeEnd(_ u: [UInt16], _ i: Int) -> Int? {
    let n = u.count
    // CSI: ESC [ [0-?]* [ -/]* [@-~]. The three classes are disjoint, so greedy runs decide it.
    if i + 1 < n, u[i + 1] == 0x5B {
      var j = i + 2
      while j < n, (0x30...0x3F).contains(u[j]) { j += 1 }
      while j < n, (0x20...0x2F).contains(u[j]) { j += 1 }
      if j < n, (0x40...0x7E).contains(u[j]) { return j + 1 }
    }
    // OSC: ESC ] [^BEL ESC]* (BEL | ESC \)?
    if i + 1 < n, u[i + 1] == 0x5D {
      var j = i + 2
      while j < n, u[j] != 0x07, u[j] != 0x1B { j += 1 }
      if j < n, u[j] == 0x07 { return j + 1 }
      if j + 1 < n, u[j] == 0x1B, u[j + 1] == 0x5C { return j + 2 }
      return j
    }
    // ESC [@-Z\\-_]: one more unit.
    if i + 1 < n, (0x40...0x5A).contains(u[i + 1]) || (0x5C...0x5F).contains(u[i + 1]) { return i + 2 }
    return nil
  }

  /// `/rate limit|secondary rate|abuse detection|HTTP 429/i`.
  public static func isRateLimited(_ stderr: String) -> Bool {
    let lower = stderr.asciiLowercased
    return ["rate limit", "secondary rate", "abuse detection", "http 429"].contains { lower.jsIncludes($0) }
  }

  /// gh says it has no usable login (rather than failing for another reason).
  public static func isSignedOut(_ output: String) -> Bool {
    let lower = output.asciiLowercased
    let network = [
      "timeout", "timed out", "dial tcp", "no such host", "network", "connection refused", "connection reset",
      "could not resolve",
    ]
    if network.contains(where: { lower.jsIncludes($0) }) { return false }
    let words = ["not logged in", "gh auth login", "authentication required", "http 401", "bad credentials"]
    return words.contains { lower.jsIncludes($0) } || hasInvalidToken(Array(lower.utf16))
  }

  /// `/token .* (is )?invalid/`: `token ` and, later on the same line, ` invalid` (` is invalid` contains it).
  static func hasInvalidToken(_ u: [UInt16]) -> Bool {
    let token = Array("token ".utf16)
    let invalid = Array(" invalid".utf16)
    var i = 0
    while i + token.count <= u.count {
      if u[i..<i + token.count].elementsEqual(token) {
        var j = i + token.count
        while j + invalid.count <= u.count {
          if u[j..<j + invalid.count].elementsEqual(invalid) { return true }
          if isLineTerminator(u[j]) { break }
          j += 1
        }
      }
      i += 1
    }
    return false
  }

  /// What `.` does not match.
  static func isLineTerminator(_ unit: UInt16) -> Bool {
    unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029
  }

  /// The end of what a command printed, on one line (an error to show): `lastLines` in git/run.ts.
  public static func lastLines(_ text: String, lines: Int = 3, max: Int = 500) -> String {
    let parts = JSText.trim(text).jsSplit("\n")
    return parts.suffix(lines).joined(separator: " ").jsSlice(0, max)
  }

  /// The hosts `gh auth status` says it is logged in to, lower case: "Logged in to HOST account NAME" or "… as NAME".
  public static func ghLoggedInHosts(_ printed: String) -> Set<String> {
    let u = Array(printed.utf16)
    let lead = Array("Logged in to ".utf16)
    var hosts = Set<String>()
    var i = 0
    while i + lead.count <= u.count {
      guard u[i..<i + lead.count].elementsEqual(lead) else {
        i += 1
        continue
      }
      var j = i + lead.count
      while j < u.count, !JSText.isWhitespace(u[j]) { j += 1 }
      let host = u[(i + lead.count)..<j]
      let rest = u[j...]
      if !host.isEmpty, rest.starts(with: " account ".utf16) || rest.starts(with: " as ".utf16) {
        hosts.insert(JSText.string(host).lowercased())
        i = j + (rest.starts(with: " account ".utf16) ? 9 : 4)
      } else {
        i += 1
      }
    }
    return hosts
  }

  // MARK: Remotes

  /// A remote URL (`git@host:o/r.git`, `ssh://…`, `https://…`, `git://…`) → host / owner / name; nil for local paths.
  public static func repoFromRemoteUrl(_ url: String) -> IssueWatchRepo? {
    let text = Array(JSText.trim(url).utf16)
    guard let (host, path) = fullUrl(text) ?? scpUrl(text) else { return nil }
    guard JSCheck.matches(JSText.string(host), all: IssueWatch.hostUnit, min: 1, max: 253) else { return nil }
    var units = Array(path)
    while units.last == 0x2F { units.removeLast() }
    if units.count >= 4, units.suffix(4).elementsEqual(".git".utf16) { units.removeLast(4) }
    let parts = units.split(separator: 0x2F, omittingEmptySubsequences: false).map { JSText.string($0) }
    guard parts.count == 2 else { return nil }
    let owner = parts[0]
    let name = parts[1]
    guard isSegment(owner), isSegment(name), name != ".", name != ".." else { return nil }
    return IssueWatchRepo(host: JSText.string(host).lowercased(), owner: owner, name: name)
  }

  /// `/^[A-Za-z0-9_.][A-Za-z0-9_.-]{0,99}$/`.
  static func isSegment(_ s: String) -> Bool {
    JSCheck.matches(s, first: JSCheck.alnum(or: "_."), rest: JSCheck.alnum(or: "_.-"), maxRest: 99)
  }

  static func isSpace(_ unit: UInt16) -> Bool { JSText.isWhitespace(unit) }

  /// `[^@/\s]+@` at `i`: the index after the `@`, or nil.
  static func userinfo(_ u: [UInt16], _ i: Int) -> Int? {
    var j = i
    while j < u.count, u[j] != 0x40, u[j] != 0x2F, !isSpace(u[j]) { j += 1 }
    return j > i && j < u.count && u[j] == 0x40 ? j + 1 : nil
  }

  /// `(.+)$` from `i`: at least one unit and no line terminator up to the end.
  static func restOfLine(_ u: [UInt16], _ i: Int) -> ArraySlice<UInt16>? {
    guard i < u.count, !u[i...].contains(where: isLineTerminator) else { return nil }
    return u[i...]
  }

  /// `/^(?:ssh|https?|git|git\+ssh):\/\/(?:[^@/\s]+@)?([^/:\s]+)(?::\d+)?\/(.+)$/`.
  static func fullUrl(_ u: [UInt16]) -> (ArraySlice<UInt16>, ArraySlice<UInt16>)? {
    let text = JSText.string(u)
    guard
      let scheme = ["ssh://", "https://", "http://", "git://", "git+ssh://"].first(where: { text.jsStarts(with: $0) })
    else { return nil }
    let start = scheme.utf16.count
    func after(_ from: Int) -> (ArraySlice<UInt16>, ArraySlice<UInt16>)? {
      var j = from
      while j < u.count, u[j] != 0x2F, u[j] != 0x3A, !isSpace(u[j]) { j += 1 }
      guard j > from else { return nil }
      let host = u[from..<j]
      if j < u.count, u[j] == 0x3A {
        var k = j + 1
        while k < u.count, JSCheck.isDigit(u[k]) { k += 1 }
        guard k > j + 1 else { return nil }
        j = k
      }
      guard j < u.count, u[j] == 0x2F, let path = restOfLine(u, j + 1) else { return nil }
      return (host, path)
    }
    // With the user part first; without it, as the regular expression backtracks.
    if let hostStart = userinfo(u, start), let found = after(hostStart) { return found }
    return after(start)
  }

  /// `/^(?:[^@/\s]+@)?([^:/\s]+):(?!\/)(.+)$/` on a text without `://`.
  static func scpUrl(_ u: [UInt16]) -> (ArraySlice<UInt16>, ArraySlice<UInt16>)? {
    guard !JSText.string(u).jsIncludes("://") else { return nil }
    func after(_ from: Int) -> (ArraySlice<UInt16>, ArraySlice<UInt16>)? {
      var j = from
      while j < u.count, u[j] != 0x3A, u[j] != 0x2F, !isSpace(u[j]) { j += 1 }
      guard j > from, j < u.count, u[j] == 0x3A, j + 1 < u.count, u[j + 1] != 0x2F,
        let path = restOfLine(u, j + 1)
      else { return nil }
      return (u[from..<j], path)
    }
    if let hostStart = userinfo(u, 0), let found = after(hostStart) { return found }
    return after(0)
  }

  /// The remote `gh repo set-default` picked (`remote.<name>.gh-resolved` in `git config --get-regexp` output), or nil.
  public static func ghResolvedRemote(_ configOutput: String) -> String? {
    let lead = Array("remote.".utf16)
    let mark = Array(".gh-resolved".utf16)
    for raw in configOutput.jsSplit("\n") {
      let u = Array(JSText.trim(raw).utf16)
      guard u.starts(with: lead) else { continue }
      // `(.+)` is greedy: the last `.gh-resolved` followed by white space and something, with no line terminator before.
      var p = u.count - mark.count
      while p > lead.count {
        if u[p..<p + mark.count].elementsEqual(mark), !u[lead.count..<p].contains(where: isLineTerminator) {
          var q = p + mark.count
          if q < u.count, isSpace(u[q]) {
            while q < u.count, isSpace(u[q]) { q += 1 }
            if q < u.count { return JSText.string(u[lead.count..<p]) }
          }
        }
        p -= 1
      }
    }
    return nil
  }

  // MARK: Logins and the label timeline (src/main/issue-watch/github.ts)

  /// A login from GitHub, safe to put into an API path (letters, digits and single hyphens):
  /// `/^[A-Za-z0-9](?:[A-Za-z0-9-]{0,98}[A-Za-z0-9])?$/`.
  public static func isLogin(_ raw: String) -> Bool {
    let u = Array(raw.utf16)
    guard let first = u.first, let last = u.last, u.count <= 100, JSCheck.isAlnum(first), JSCheck.isAlnum(last) else {
      return false
    }
    return u.allSatisfy { JSCheck.isAlnum($0) || $0 == 0x2D }
  }

  /// The timeline's `labeled` events for `label` (`gh api …/timeline --paginate --slurp`: pages of events), the last
  /// 500 events looked at, newest first.
  public static func labeledEvents(_ pages: OrderedJSON?, label: String) -> [(actor: String, at: Double)] {
    let events = (pages?.array ?? []).flatMap { page in page.array ?? [page] }.suffix(500)
    let hits: [(actor: String, at: Double)] = events.compactMap { event in
      guard let e = event.object, e["event"] == .string("labeled") else { return nil }
      guard let named = e["label"]?.object?["name"]?.string, IssueWatch.same(named, label),
        let actor = e["actor"]?.object?["login"]?.string, let created = e["created_at"]?.string,
        let at = JSDate.parse(created)
      else { return nil }
      return (actor, at)
    }
    return IssueWatch.stableSorted(hits) { $0.at > $1.at }
  }
}

/// The captured script's shell (src/shared/script-launch.ts), ported for 验收 only.
/// TODO(N2): share with the script-run port once one lands.
public enum IssueWatchScriptText {
  /// Stdout and stderr kept from a captured script. The tail, so a long run stays bounded.
  public static let maxScriptOutput = 8 * 1024

  /// Login-shell arguments that run `script` under `/bin/sh -e`, so the PATH matches a terminal.
  public static func runShellArgs(_ script: String) -> [String] {
    ["-l", "-i", "-c", "/bin/sh -ec \(shellQuote(script))"]
  }

  /// `'…'` with each `'` written `'\''`, unit by unit (agent-launch.ts's `shellQuote`).
  static func shellQuote(_ value: String) -> String {
    "'" + JSText.string(value.utf16.flatMap { $0 == 0x27 ? Array("'\\''".utf16) : [$0] }) + "'"
  }

  /// Appends `chunk` and, past maxScriptOutput UTF-16 units, keeps the tail. A cut that lands mid-line drops that
  /// partial first line when a later newline exists.
  public static func appendScriptOutput(_ current: String, _ chunk: String) -> String {
    let next = current + chunk
    let length = next.jsLength
    if length <= maxScriptOutput { return next }
    let cut = next.jsSlice(length - maxScriptOutput)
    guard let newline = Array(cut.utf16).firstIndex(of: 0x0A), newline != cut.jsLength - 1 else { return cut }
    return cut.jsSlice(newline + 1)
  }
}

/// The words of the watcher and its gh calls (src/main/issue-watch/watcher.ts, github.ts), for WaviCore.
public enum IssueWatchMessage {
  public static func invalid(_ lang: Lang) -> String { localized("请求无效", lang) }
  public static func notClaimed(_ lang: Lang) -> String { localized("这个 issue 不在自动领取的记录里", lang) }
  public static func notWorking(_ lang: Lang) -> String { localized("这个 issue 现在不在能验收的状态", lang) }
  public static func alreadyAccepting(_ lang: Lang) -> String { localized("验收已经在跑", lang) }
  public static func projectGone(_ lang: Lang) -> String { localized("项目不在了", lang) }
  public static func worktreeGone(_ lang: Lang) -> String { localized("worktree 不在了", lang) }
  public static func acceptCrashed(_ why: String, _ lang: Lang) -> String { localized("验收命令没能运行：\(why)", lang) }
  public static func rateLimited(_ lang: Lang) -> String { localized("到了 GitHub 的请求上限，稍后再试", lang) }
  public static func signedOut(_ lang: Lang) -> String { localized("gh 还没有登录：在终端运行 gh auth login", lang) }
  public static func ghMissing(_ lang: Lang) -> String { localized("没有找到 gh：装好 GitHub CLI 并运行 gh auth login", lang) }
  public static func ghExit(_ code: Int, _ lang: Lang) -> String { localized("gh 退出码 \(code)", lang) }
  public static func noJson(_ lang: Lang) -> String { localized("gh 没有输出 JSON", lang) }
  public static func unreadable(_ lang: Lang) -> String { localized("gh 的输出读不懂", lang) }
  public static func assignFailed(_ why: String, _ lang: Lang) -> String { localized("指派失败：\(why)", lang) }
  public static func eyesFailed(_ why: String, _ lang: Lang) -> String { localized("没能加 👀：\(why)", lang) }
  /// Between the two notes of a claim that failed twice.
  public static func bothFailed(_ lang: Lang) -> String { lang == .zh ? "；" : "; " }
}
