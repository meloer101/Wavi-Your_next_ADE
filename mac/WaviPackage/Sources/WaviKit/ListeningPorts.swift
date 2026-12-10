// Listening ports of each session's process tree (PRD F14), the pure half of the port of src/shared/browser.ts's
// ports section: `ps` and `lsof` output parsing, the process tree, the tag's label, the agent-CLI filter, merging and
// change detection. WaviCore's PortScanner runs the tools. Strings are read in UTF-16 units and the regexes are run
// by JSRegex, as JavaScript does. Replayed against Vectors/browser-ports.json (src/shared/browser.vectors.test.ts).

/// A port a session's process listens on (`ListeningPort`).
public struct ListeningPort: Hashable, Sendable {
  public var port: Int
  public var pid: Int
  /// Where to open it: "localhost" for loopback / all-interface binds, else the bound address (IPv6 in brackets).
  public var host: String
  /// Short name for the tag, e.g. "vite" ("" when nothing better than the runtime is known).
  public var label: String

  public init(port: Int, pid: Int, host: String, label: String) {
    self.port = port
    self.pid = pid
    self.host = host
    self.label = label
  }
}

/// One line of `ps -A -o pid=,ppid=,args=` (`ProcessInfo` in the TS; Foundation has that name).
public struct PsProcess: Hashable, Sendable {
  public var pid: Int
  public var ppid: Int
  public var args: String

  public init(pid: Int, ppid: Int, args: String) {
    self.pid = pid
    self.ppid = ppid
    self.args = args
  }
}

/// One listener `lsof -F pn` printed. `pid` is JavaScript's `Number(…)` of the `p` line, so it can be a fraction, NaN
/// or infinite; only a whole pid can be in a process tree.
public struct LsofListener: Equatable, Sendable {
  public var pid: Double
  public var port: Int
  public var host: String
}

public enum ListeningPorts {
  static let maxPort = 65535

  /// `/bin/ps`'s arguments: every process, its parent and its command line, no header.
  public static let psArgs = ["-A", "-o", "pid=,ppid=,args="]

  /// `/usr/sbin/lsof`'s arguments: TCP listeners of `pids` only, numeric, as `p<pid>` / `n<address>:<port>` lines.
  public static func lsofArgs(pids: [Int]) -> [String] {
    ["-nP", "-a", "-iTCP", "-sTCP:LISTEN", "-p", pids.map(String.init).joined(separator: ","), "-F", "pn"]
  }

  private static let psLine = JSRegex(#"^\s*(\d+)\s+(\d+)\s+(.*)$"#)

  /// `ps -A -o pid=,ppid=,args=` → processes (`parsePs`).
  public static func parsePs(_ output: String) -> [PsProcess] {
    output.jsSplit("\n").compactMap { line in
      guard let match = psLine.exec(line), let pid = match[1], let ppid = match[2] else { return nil }
      return PsProcess(pid: JSNumber.digits(pid), ppid: JSNumber.digits(ppid), args: (match[3] ?? "").jsTrimmed)
    }
  }

  /// `root` and every process below it, breadth first (`processTree`); a root `ps` did not list stands alone.
  public static func processTree(_ processes: [PsProcess], root: Int) -> [PsProcess] {
    var children: [Int: [PsProcess]] = [:]
    for p in processes { children[p.ppid, default: []].append(p) }
    var result = [processes.first { $0.pid == root } ?? PsProcess(pid: root, ppid: 0, args: "")]
    var seen: Set<Int> = [root]
    var i = 0
    while i < result.count {
      for child in children[result[i].pid] ?? [] where seen.insert(child.pid).inserted {
        result.append(child)
      }
      i += 1
    }
    return result
  }

  private static let brackets = JSRegex(#"^\[|\]$"#)

  /// The host to open a port bound to `address` at (`hostForBind`).
  static func hostForBind(_ address: String) -> String {
    let bare = JSText.string(brackets.removingMatches(Array(address.utf16)))
    if ["*", "0.0.0.0", "::", "::1", "localhost", "::ffff:127.0.0.1"].contains(where: bare.jsEquals)
      || bare.jsStarts(with: "127.")
    {
      return "localhost"
    }
    return bare.jsIncludes(":") ? "[\(bare)]" : bare
  }

  private static let nameLine = JSRegex(#"^n(.*):(\d+)$"#)

  /// `lsof -nP -a -iTCP -sTCP:LISTEN -p <pids> -F pn` → listeners (`parseLsofListen`). The same port bound twice
  /// (IPv4 and IPv6) counts once, preferring a bind reachable as localhost; sorted by port.
  public static func parseLsofListen(_ output: String) -> [LsofListener] {
    var found: [Int: LsofListener] = [:]
    var pid = 0.0
    for line in output.jsSplit("\n") {
      if line.jsStarts(with: "p") {
        pid = JSNumber.parse(line.jsDropFirst(1))
      } else if line.jsStarts(with: "n") {
        guard let match = nameLine.exec(line), let digits = match[2] else { continue }
        let port = JSNumber.digits(digits)
        // `pid <= 0` is false for NaN, as in the TS.
        if pid <= 0 || !(port > 0 && port <= maxPort) { continue }
        let host = hostForBind(match[1] ?? "")
        if let existing = found[port], existing.host == "localhost" || host != "localhost" { continue }
        found[port] = LsofListener(pid: pid, port: port, host: host)
      }
    }
    return found.values.sorted { $0.port < $1.port }
  }

  /// The URL a port tag opens (`portUrl`).
  public static func url(_ port: ListeningPort) -> String { "http://\(port.host):\(port.port)/" }

  /// Ports of several sessions (one worktree) as one list: each port once, the first seen, sorted (`mergePorts`).
  public static func merge(_ lists: [[ListeningPort]]) -> [ListeningPort] {
    var byPort: [Int: ListeningPort] = [:]
    for list in lists {
      for p in list where byPort[p.port] == nil { byPort[p.port] = p }
    }
    return byPort.values.sorted { $0.port < $1.port }
  }

  /// Tools worth naming on a tag, matched against the listening process's command line (`KNOWN_SERVERS`).
  private static let knownServers: [(name: String, pattern: JSRegex)] = [
    "storybook", "vite", "next", "nuxt", "astro", "remix", "webpack", "parcel", "expo", "wrangler", "jupyter", "rails",
    "django", "flask", "uvicorn", "gunicorn", "hugo", "jekyll",
  ].map { ($0, JSRegex(#"(^|[\s/@])"# + $0 + #"(?:[\s./@-]|$)"#)) }

  private static let runtimes = Set(
    ["node", "bun", "deno", "python", "python3", "ruby", "java", "php", "sh", "bash", "zsh"].map(\.jsKey))
  private static let pythonVersion = JSRegex(#"^python\d"#)

  /// "vite" for `node /x/node_modules/.bin/vite --port 5173`; the binary's name (16 UTF-16 units at most) when it is
  /// not a runtime; else "" (`serverLabel`).
  public static func serverLabel(_ args: String) -> String {
    let lower = MarkdownModel.jsLowercased(args)
    let units = Array(lower.utf16)
    if let known = knownServers.first(where: { $0.pattern.test(units) }) { return known.name }
    let binary = lastPathPart(firstWord(units))
    guard !binary.isEmpty, !runtimes.contains(binary), !pythonVersion.test(binary) else { return "" }
    return JSText.string(binary.prefix(16))
  }

  /// Every agent's program name, and the separate terminal UI's (`AGENT_BINARIES`).
  static let agentBinaries = Set(
    CliAgent.allCases.flatMap { agent in [agent.spec.binary] + (agent.spec.tui.map { [$0.binary] } ?? []) }.map(\.jsKey)
  )
  private static let version = JSRegex(#"^\d+(\.\d+)+$"#)

  /// Whether a process is an agent CLI itself (its args as `ps` prints them). Its own listeners (Claude Code's local
  /// sockets) are not the user's dev servers, so they get no tag. Claude Code runs as `…/claude/versions/2.1.310`
  /// (`isAgentCli`).
  public static func isAgentCli(_ args: String) -> Bool {
    var parts = firstWord(Array(args.jsTrimmed.utf16)).split(separator: 0x2F, omittingEmptySubsequences: false)
    let name = Array(parts.removeLast())
    return agentBinaries.contains(name)
      || (parts.contains { $0.elementsEqual("claude".utf16) } && version.test(name))
  }

  /// The listener from this session's scan whose pid is `pid`; nil unless `pid` is positive and this list contains
  /// it (`sessionListener`). Callers pass one session's scan, never a merged list.
  public static func sessionListener(_ ports: [ListeningPort], pid: Int) -> ListeningPort? {
    guard pid > 0 else { return nil }
    return ports.first { $0.pid == pid }
  }

  /// Whether two port lists differ (order-insensitive), so unchanged polls publish nothing (`portsChanged`). As in the
  /// TS, the lists are compared by the length and the `port:pid:host:label` text of each entry.
  public static func changed(_ a: [ListeningPort], _ b: [ListeningPort]) -> Bool {
    if a.count != b.count { return true }
    func key(_ p: ListeningPort) -> [UInt16] { "\(p.port):\(p.pid):\(p.host):\(p.label)".jsKey }
    let left = Set(a.map(key))
    return b.contains { !left.contains(key($0)) }
  }

  /// `text.split(/\s+/)[0]`: the units before the first JavaScript whitespace.
  private static func firstWord(_ units: [UInt16]) -> [UInt16] {
    Array(units.prefix { !JSText.isWhitespace($0) })
  }

  /// `text.split('/').pop()`.
  private static func lastPathPart(_ units: [UInt16]) -> [UInt16] {
    guard let slash = units.lastIndex(of: 0x2F) else { return units }
    return Array(units[(slash + 1)...])
  }
}
