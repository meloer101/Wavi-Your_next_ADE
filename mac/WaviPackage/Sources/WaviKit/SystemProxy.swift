// The macOS system proxy for what Wavi starts (src/main/system-proxy.ts, PRD §6.18; PRD §6.21): command-line agents
// and tools read a proxy only from HTTPS_PROXY / HTTP_PROXY / ALL_PROXY, never from System Settings, and an app opened
// from the Finder or Dock gets no shell environment. The pure half: `scutil --proxy` and PAC answers read, the
// variables a proxy gives, and putting them into an environment. Following the system proxy is WaviCore's
// `SystemProxyFollower`.
import Foundation

public struct SystemProxy: Hashable, Sendable {
  public var https: String?
  public var http: String?
  public var socks: String?
  /// Bypass list, as System Settings has it (`*.local`, `169.254/16`).
  public var exceptions: [String]
  /// Only an automatic configuration (PAC) is set: the proxy has to be resolved per URL.
  public var pacOnly: Bool

  public init(
    https: String? = nil, http: String? = nil, socks: String? = nil, exceptions: [String] = [], pacOnly: Bool = false
  ) {
    self.https = https
    self.http = http
    self.socks = socks
    self.exceptions = exceptions
    self.pacOnly = pacOnly
  }
}

extension SystemProxy {
  /// The variables a proxy can come from, upper and lower case (curl reads only the lower-case http one).
  public static let proxyVars = ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy", "ALL_PROXY", "all_proxy"]
  /// What `apply` sets or takes out.
  public static let managedVars = proxyVars + ["NO_PROXY", "no_proxy"]
  /// Always direct, whatever the system list says.
  static let local = ["localhost", "127.0.0.1", "::1"]
  /// The URL a PAC is asked about: an agent's API, never a local or intranet one.
  public static let pacProbe = "https://api.anthropic.com"

  /// `hasProxyEnv`: any proxy variable set and not empty.
  public static func hasProxyEnv(_ env: [String: String]) -> Bool {
    proxyVars.contains { !(env[$0] ?? "").isEmpty }
  }

  /// The lines of `text` as JavaScript's multiline `^` and `$` see them.
  static func lines(_ text: String) -> [Substring.UTF16View] {
    text.utf16.split(omittingEmptySubsequences: false) { [0x0A, 0x0D, 0x2028, 0x2029].contains($0) }
  }

  /// A line matching `^\s*<key> : (.+)$`: the text after the separator, else nil.
  static func field(_ line: Substring.UTF16View, key: some Collection<UInt16>) -> String? {
    let rest = line.drop { JSText.isWhitespace($0) }
    guard rest.starts(with: key) else { return nil }
    return separated(rest.dropFirst(key.count))
  }

  /// ` : (.+)$`: the text after the separator when there is some, else nil.
  static func separated(_ text: Substring.UTF16View) -> String? {
    let separator = Array(" : ".utf16)
    guard text.starts(with: separator) else { return nil }
    let value = text.dropFirst(separator.count)
    return value.isEmpty ? nil : JSText.string(value)
  }

  /// `parseScutilProxy`: `scutil --proxy` → the proxies that are switched on.
  public static func parseScutil(_ text: String) -> SystemProxy {
    let all = lines(text)
    func value(_ key: String) -> String? {
      let units = Array(key.utf16)
      for line in all { if let found = field(line, key: units) { return found.jsTrimmed } }
      return nil
    }
    func on(_ kind: String) -> String? {
      let host = value("\(kind)Proxy")
      let port = value("\(kind)Port")
      guard value("\(kind)Enable") == "1", let host, !host.isEmpty else { return nil }
      return port.map { $0.isEmpty ? host : "\(host):\($0)" } ?? host
    }
    var exceptions: [String] = []
    // `/ExceptionsList : <array> \{([\s\S]*?)\}/`, then `/^\s*\d+ : (.+)$/gm` in it.
    let units = Array(text.utf16)
    let open = Array("ExceptionsList : <array> {".utf16)
    if let start = firstIndex(of: open, in: units), let close = units[(start + open.count)...].firstIndex(of: 0x7D) {
      for line in lines(JSText.string(units[(start + open.count)..<close])) {
        let rest = line.drop { JSText.isWhitespace($0) }
        let digits = rest.prefix { JSCheck.isDigit($0) }
        guard !digits.isEmpty, let item = separated(rest.dropFirst(digits.count)) else { continue }
        let trimmed = item.jsTrimmed
        if !trimmed.isEmpty { exceptions.append(trimmed) }
      }
    }
    let https = on("HTTPS")
    let http = on("HTTP")
    let socks = on("SOCKS")
    let pacOnly = https == nil && http == nil && socks == nil && value("ProxyAutoConfigEnable") == "1"
    return SystemProxy(https: https, http: http, socks: socks, exceptions: exceptions, pacOnly: pacOnly)
  }

  static func firstIndex(of needle: [UInt16], in haystack: [UInt16]) -> Int? {
    guard needle.count <= haystack.count else { return nil }
    for i in 0...(haystack.count - needle.count) where haystack[i..<(i + needle.count)].elementsEqual(needle) {
      return i
    }
    return nil
  }

  /// `proxyOfPac`: a PAC answer (`PROXY h:p; DIRECT`, `SOCKS5 h:p`) → its first proxy.
  public static func proxyOfPac(_ answer: String) -> SystemProxy {
    for entry in answer.jsSplit(";").map(\.jsTrimmed) {
      // `entry.split(/\s+/)`: the entry is trimmed, so the first part is the kind and the second the address.
      let parts = entry.utf16.split(omittingEmptySubsequences: true) { JSText.isWhitespace($0) }.map {
        JSText.string($0)
      }
      guard parts.count >= 2 else { continue }
      let (kind, address) = (parts[0], parts[1])
      if kind == "PROXY" || kind == "HTTPS" { return SystemProxy(https: address, http: address) }
      if kind == "SOCKS" || kind == "SOCKS5" { return SystemProxy(socks: address) }
    }
    return SystemProxy()
  }

  /// `proxyEnv`: the variables for this proxy, both cases; empty when no proxy is on. (`pacOnly` is not read.)
  public var env: [String: String] {
    var env: [String: String] = [:]
    func set(_ key: String, _ value: String) {
      env[key] = value
      env[key.lowercased()] = value
    }
    let http = self.http ?? self.https
    let https = self.https ?? self.http
    if let https, !https.isEmpty { set("HTTPS_PROXY", "http://\(https)") }
    if let http, !http.isEmpty { set("HTTP_PROXY", "http://\(http)") }
    // socks5h: names are resolved by the proxy (as a SOCKS proxy in System Settings does).
    if let socks, !socks.isEmpty { set("ALL_PROXY", "socks5h://\(socks)") }
    if env.isEmpty { return [:] }
    let bypass = exceptions.map { $0.jsStarts(with: "*.") ? $0.jsDropFirst(1) : $0 }.filter {
      !$0.jsIncludes("<") && !$0.jsIncludes(" ")
    }
    var seen = Set<[UInt16]>()
    let list = (Self.local + bypass).filter { seen.insert($0.jsKey).inserted }
    set("NO_PROXY", list.joined(separator: ","))
    return env
  }

  /// `applyProxyEnv`: puts `next` in `env`, taking out what an earlier call put there and is gone now. `ownNoProxy`
  /// is a bypass list the user set themselves: kept, and merged with the system's.
  public static func apply(_ next: [String: String], to env: inout [String: String], ownNoProxy: String?) {
    for key in managedVars {
      var value = next[key]
      if key == "NO_PROXY" || key == "no_proxy" {
        let joined = [ownNoProxy, value].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ",")
        value = joined.isEmpty ? nil : joined
      }
      env[key] = value
    }
  }
}
