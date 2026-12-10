// The part of the WHATWG URL parser the built-in browser's rules use (`new URL(text)` without a base in
// src/shared/browser.ts and src/main/browser/file-scheme.ts): http(s) / ws(s) / ftp with their host (domain, IPv4 in
// every numeric form, IPv6), port, path (dot segments, backslashes), query and fragment percent-encoded as Node does;
// other schemes with an opaque host (`wavi-file://<id>/…`) or an opaque path (`javascript:…`). Not covered: hosts that
// are not ASCII after percent-decoding (the TS punycodes them; here they fail to parse) and `file:` URLs beyond their
// scheme. Replayed against Vectors/browser-rules.json (src/shared/browser-rules.vectors.test.ts).
import Foundation

public struct WebURL: Equatable, Sendable {
  /// Lowercased, without the colon.
  public var scheme: String
  public var username = ""
  public var password = ""
  /// The serialized host (brackets for IPv6); nil when the URL has no authority.
  public var host: String?
  /// nil when absent or the scheme's default.
  public var port: Int?
  /// The serialized path (`pathname`).
  public var path = ""
  /// Without the "?"; nil when absent.
  public var query: String?
  /// Without the "#"; nil when absent.
  public var fragment: String?
  /// A cannot-be-a-base URL (`javascript:…`): its path is one opaque string.
  var opaquePath = false

  static let defaultPorts: [String: Int] = ["http": 80, "https": 443, "ws": 80, "wss": 443, "ftp": 21]
  static let specialSchemes: Set<String> = ["http", "https", "ws", "wss", "ftp", "file"]

  public var isSpecial: Bool { Self.specialSchemes.contains(scheme) }
  /// `hostname`.
  public var hostname: String { host ?? "" }
  /// `host`: the host and the port when there is one.
  public var hostAndPort: String { port.map { "\(hostname):\($0)" } ?? hostname }
  /// `search`: "" for no or an empty query.
  public var search: String { query.map { $0.isEmpty ? "" : "?" + $0 } ?? "" }
  /// `hash`: "" for no or an empty fragment.
  public var hash: String { fragment.map { $0.isEmpty ? "" : "#" + $0 } ?? "" }
  /// `origin`: "null" for every scheme but the special ones with a host (as Node computes it).
  public var origin: String {
    guard isSpecial, scheme != "file", host != nil else { return "null" }
    return "\(scheme)://\(hostAndPort)"
  }

  public var href: String {
    var out = scheme + ":"
    if let host {
      out += "//"
      if !username.isEmpty || !password.isEmpty {
        out += username
        if !password.isEmpty { out += ":" + password }
        out += "@"
      }
      out += host
      if let port { out += ":\(port)" }
    }
    out += path
    if let query { out += "?" + query }
    if let fragment { out += "#" + fragment }
    return out
  }

  // MARK: - Parsing

  /// `new URL(text)`; nil where it throws (and for the cases this port does not cover, see the header).
  public static func parse(_ text: String) -> WebURL? {
    var scalars = Array(text.unicodeScalars)
    while let first = scalars.first, first.value <= 0x20 { scalars.removeFirst() }
    while let last = scalars.last, last.value <= 0x20 { scalars.removeLast() }
    scalars.removeAll { $0 == "\t" || $0 == "\n" || $0 == "\r" }
    guard let colon = scalars.firstIndex(of: ":"), colon > 0, isAlpha(scalars[0]),
      scalars[1..<colon].allSatisfy({ isAlpha($0) || isDigit($0) || $0 == "+" || $0 == "-" || $0 == "." })
    else { return nil }
    let scheme = String(String.UnicodeScalarView(scalars[0..<colon])).lowercased()
    var url = WebURL(scheme: scheme)
    var rest = Array(scalars[(colon + 1)...])
    // Fragment and query come off the end first: neither delimiter appears earlier in a host or a path.
    if let hashAt = rest.firstIndex(of: "#") {
      url.fragment = encode(rest[(hashAt + 1)...], fragmentSet)
      rest = Array(rest[..<hashAt])
    }
    if let queryAt = rest.firstIndex(of: "?") {
      url.query = encode(rest[(queryAt + 1)...], url.isSpecial ? specialQuerySet : querySet)
      rest = Array(rest[..<queryAt])
    }
    if scheme == "file" {
      var path = rest[...]
      url.host = ""
      if rest.starts(with: ["/", "/"]) {
        let hostEnd = rest[2...].firstIndex { $0 == "/" || $0 == "\\" } ?? rest.endIndex
        url.host = String(String.UnicodeScalarView(rest[2..<hostEnd])).lowercased()
        path = rest[hostEnd...]
      }
      url.path = "/" + segments(path, special: true).joined(separator: "/")
      return url
    }
    if url.isSpecial {
      let start = rest.firstIndex { $0 != "/" && $0 != "\\" } ?? rest.endIndex
      let authorityEnd = rest[start...].firstIndex { $0 == "/" || $0 == "\\" } ?? rest.endIndex
      guard url.parseAuthority(rest[start..<authorityEnd]) else { return nil }
      url.path = "/" + segments(rest[authorityEnd...], special: true).joined(separator: "/")
      return url
    }
    if rest.starts(with: ["/", "/"]) {
      let authorityEnd = rest[2...].firstIndex(of: "/") ?? rest.endIndex
      guard url.parseAuthority(rest[2..<authorityEnd]) else { return nil }
      let path = rest[authorityEnd...]
      url.path = path.isEmpty ? "" : "/" + segments(path, special: false).joined(separator: "/")
    } else if rest.first == "/" {
      url.path = "/" + segments(rest[...], special: false).joined(separator: "/")
    } else {
      url.opaquePath = true
      url.path = encode(rest[...], c0Set)
    }
    return url
  }

  /// `user:pass@host:port`.
  private mutating func parseAuthority(_ authority: ArraySlice<Unicode.Scalar>) -> Bool {
    var hostPort = authority
    if let at = authority.lastIndex(of: "@") {
      let info = authority[authority.startIndex..<at]
      if let colon = info.firstIndex(of: ":") {
        username = Self.encode(info[info.startIndex..<colon], Self.userinfoSet)
        password = Self.encode(info[(colon + 1)...], Self.userinfoSet)
      } else {
        username = Self.encode(info, Self.userinfoSet)
      }
      hostPort = authority[(at + 1)...]
    }
    var hostPart = hostPort
    var portPart: ArraySlice<Unicode.Scalar>?
    var inBrackets = false
    for i in hostPort.indices {
      let c = hostPort[i]
      if c == "[" { inBrackets = true } else if c == "]" { inBrackets = false }
      if c == ":" && !inBrackets {
        hostPart = hostPort[hostPort.startIndex..<i]
        portPart = hostPort[(i + 1)...]
        break
      }
    }
    if let portPart, !portPart.isEmpty {
      guard portPart.allSatisfy(Self.isDigit) else { return false }
      let digits = String(String.UnicodeScalarView(portPart)).drop { $0 == "0" }
      guard digits.count <= 5, let value = Int(digits.isEmpty ? "0" : String(digits)), value <= 65535 else {
        return false
      }
      port = Self.defaultPorts[scheme] == value ? nil : value
    }
    if isSpecial {
      guard !hostPart.isEmpty, let parsed = Self.domainHost(hostPart) else { return false }
      host = parsed
    } else {
      guard let parsed = Self.opaqueHost(hostPart) else { return false }
      host = parsed
    }
    return true
  }

  // MARK: Hosts

  private static func domainHost(_ input: ArraySlice<Unicode.Scalar>) -> String? {
    if input.first == "[" {
      guard input.last == "]", input.count >= 2 else { return nil }
      return ipv6(input.dropFirst().dropLast()).map { "[\($0)]" }
    }
    guard let decoded = percentDecode(input), let ascii = decoded.allSatisfy({ $0.isASCII }) ? decoded : nil else {
      return nil
    }
    let lower = String(String.UnicodeScalarView(ascii)).lowercased()
    let forbidden: Set<Unicode.Scalar> = [" ", "#", "/", ":", "<", ">", "?", "@", "[", "\\", "]", "^", "|", "%"]
    guard !lower.isEmpty,
      !lower.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || forbidden.contains($0) })
    else { return nil }
    if endsInNumber(lower) { return ipv4(lower) }
    return lower
  }

  private static func opaqueHost(_ input: ArraySlice<Unicode.Scalar>) -> String? {
    if input.first == "[" {
      guard input.last == "]", input.count >= 2 else { return nil }
      return ipv6(input.dropFirst().dropLast()).map { "[\($0)]" }
    }
    let forbidden: Set<Unicode.Scalar> = [
      "\0", "\t", "\n", "\r", " ", "#", "/", ":", "<", ">", "?", "@", "[", "\\", "]", "^", "|",
    ]
    guard !input.contains(where: forbidden.contains) else { return nil }
    return encode(input, c0Set)
  }

  private static func endsInNumber(_ host: String) -> Bool {
    var parts = host.split(separator: ".", omittingEmptySubsequences: false)
    if parts.last == "" {
      if parts.count == 1 { return false }
      parts.removeLast()
    }
    guard let last = parts.last else { return false }
    if !last.isEmpty && last.allSatisfy({ $0.isASCII && $0.isNumber }) { return true }
    return ipv4Number(last) != nil
  }

  /// A decimal, `0x` hex or leading-zero octal part.
  private static func ipv4Number(_ part: Substring) -> UInt64? {
    if part.isEmpty { return nil }
    var text = part
    var radix = 10
    if text.count >= 2, text.hasPrefix("0x") || text.hasPrefix("0X") {
      text = text.dropFirst(2)
      radix = 16
    } else if text.count >= 2, text.hasPrefix("0") {
      text = text.dropFirst()
      radix = 8
    }
    if text.isEmpty { return 0 }
    guard text.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
    if text.count > 20 { return UInt64.max }
    return UInt64(text, radix: radix)
  }

  private static func ipv4(_ host: String) -> String? {
    var parts = host.split(separator: ".", omittingEmptySubsequences: false)
    if parts.last == "", parts.count > 1 { parts.removeLast() }
    guard parts.count <= 4 else { return nil }
    var numbers: [UInt64] = []
    for part in parts {
      guard let n = ipv4Number(part) else { return nil }
      numbers.append(n)
    }
    for n in numbers.dropLast() where n > 255 { return nil }
    guard let last = numbers.last, last < UInt64(1) << (8 * UInt64(5 - numbers.count)) else { return nil }
    var value = last
    for (i, n) in numbers.dropLast().enumerated() { value += n << (8 * UInt64(3 - i)) }
    return (0..<4).map { String((value >> (8 * UInt64(3 - $0))) & 0xFF) }.joined(separator: ".")
  }

  private static func ipv6(_ input: ArraySlice<Unicode.Scalar>) -> String? {
    var pieces = [UInt16](repeating: 0, count: 8)
    var index = 0
    var compress: Int?
    let c = Array(input)
    var p = 0
    if p < c.count, c[p] == ":" {
      guard p + 1 < c.count, c[p + 1] == ":" else { return nil }
      p += 2
      index += 1
      compress = index
    }
    while p < c.count {
      if index == 8 { return nil }
      if c[p] == ":" {
        if compress != nil { return nil }
        p += 1
        index += 1
        compress = index
        continue
      }
      var value: UInt16 = 0
      var length = 0
      while length < 4, p < c.count, let digit = hexValue(c[p]) {
        value = value * 16 + digit
        p += 1
        length += 1
      }
      if p < c.count, c[p] == "." {
        if length == 0 { return nil }
        p -= length
        if index > 6 { return nil }
        var seen = 0
        while p < c.count {
          var octet: Int?
          if seen > 0 {
            guard c[p] == ".", seen < 4 else { return nil }
            p += 1
          }
          guard p < c.count, isDigit(c[p]) else { return nil }
          while p < c.count, isDigit(c[p]) {
            let n = Int(c[p].value - 0x30)
            if octet == 0 { return nil }
            octet = (octet ?? 0) * 10 + n
            if octet! > 255 { return nil }
            p += 1
          }
          pieces[index] = pieces[index] * 0x100 + UInt16(octet!)
          seen += 1
          if seen == 2 || seen == 4 { index += 1 }
        }
        if seen != 4 { return nil }
        break
      } else if p < c.count, c[p] == ":" {
        p += 1
        if p >= c.count { return nil }
      } else if p < c.count {
        return nil
      }
      pieces[index] = value
      index += 1
    }
    if let start = compress {
      var swaps = index - start
      index = 7
      while index != 0, swaps > 0 {
        pieces.swapAt(index, start + swaps - 1)
        index -= 1
        swaps -= 1
      }
    } else if index != 8 {
      return nil
    }
    // The longest run of two or more zero pieces (the first of equal ones) becomes "::".
    var best: (start: Int, length: Int)?
    var i = 0
    while i < 8 {
      if pieces[i] == 0 {
        var j = i
        while j < 8, pieces[j] == 0 { j += 1 }
        if j - i > 1, j - i > (best?.length ?? 0) { best = (i, j - i) }
        i = j
      } else {
        i += 1
      }
    }
    var out = ""
    var ignore0 = false
    for k in 0..<8 {
      if ignore0 && pieces[k] == 0 { continue }
      ignore0 = false
      if let best, best.start == k {
        out += k == 0 ? "::" : ":"
        ignore0 = true
        continue
      }
      out += String(pieces[k], radix: 16)
      if k != 7 { out += ":" }
    }
    return out
  }

  // MARK: Paths

  private static func segments(_ input: ArraySlice<Unicode.Scalar>, special: Bool) -> [String] {
    var rest = input
    if let first = rest.first, first == "/" || (special && first == "\\") { rest = rest.dropFirst() }
    var raw: [ArraySlice<Unicode.Scalar>] = []
    var start = rest.startIndex
    for i in rest.indices where rest[i] == "/" || (special && rest[i] == "\\") {
      raw.append(rest[start..<i])
      start = i + 1
    }
    raw.append(rest[start..<rest.endIndex])
    var out: [String] = []
    for (n, piece) in raw.enumerated() {
      let atEnd = n == raw.count - 1
      let buffer = encode(piece, pathSet)
      let lower = buffer.lowercased()
      if ["..", ".%2e", "%2e.", "%2e%2e"].contains(lower) {
        if !out.isEmpty { out.removeLast() }
        if atEnd { out.append("") }
      } else if [".", "%2e"].contains(lower) {
        if atEnd { out.append("") }
      } else {
        out.append(buffer)
      }
    }
    return out
  }

  // MARK: Percent-encoding

  private static let c0Set: Set<UInt32> = []
  private static let fragmentSet: Set<UInt32> = Set(" \"<>`".unicodeScalars.map(\.value))
  private static let querySet: Set<UInt32> = Set(" \"#<>".unicodeScalars.map(\.value))
  private static let specialQuerySet: Set<UInt32> = querySet.union(["'".unicodeScalars.first!.value])
  private static let pathSet: Set<UInt32> = querySet.union("?^`{}".unicodeScalars.map(\.value))
  private static let userinfoSet: Set<UInt32> = pathSet.union("/:;=@[\\]|".unicodeScalars.map(\.value))

  /// C0 controls, DEL and everything above ASCII, plus `set`, as UTF-8 %XX.
  private static func encode(_ input: ArraySlice<Unicode.Scalar>, _ set: Set<UInt32>) -> String {
    var out = ""
    for scalar in input {
      if scalar.value < 0x20 || scalar.value > 0x7E || set.contains(scalar.value) {
        for byte in String(scalar).utf8 { out += String(format: "%%%02X", byte) }
      } else {
        out.unicodeScalars.append(scalar)
      }
    }
    return out
  }

  /// %XX sequences as bytes, the rest as UTF-8; nil when the bytes are not UTF-8.
  private static func percentDecode(_ input: ArraySlice<Unicode.Scalar>) -> [Unicode.Scalar]? {
    var bytes: [UInt8] = []
    let c = Array(input)
    var i = 0
    while i < c.count {
      if c[i] == "%", i + 2 < c.count, let high = hexValue(c[i + 1]), let low = hexValue(c[i + 2]) {
        bytes.append(UInt8(high * 16 + low))
        i += 3
      } else {
        bytes.append(contentsOf: Array(String(c[i]).utf8))
        i += 1
      }
    }
    guard let text = String(validating: bytes, as: UTF8.self) else { return nil }
    return Array(text.unicodeScalars)
  }

  private static func hexValue(_ c: Unicode.Scalar) -> UInt16? {
    switch c.value {
    case 0x30...0x39: UInt16(c.value - 0x30)
    case 0x41...0x46: UInt16(c.value - 0x41 + 10)
    case 0x61...0x66: UInt16(c.value - 0x61 + 10)
    default: nil
    }
  }

  private static func isAlpha(_ c: Unicode.Scalar) -> Bool {
    (0x41...0x5A).contains(c.value) || (0x61...0x7A).contains(c.value)
  }

  private static func isDigit(_ c: Unicode.Scalar) -> Bool { (0x30...0x39).contains(c.value) }
}

extension WebURL {
  /// JavaScript's `encodeURIComponent`: everything but `A–Z a–z 0–9 - _ . ! ~ * ' ( )` as UTF-8 %XX.
  public static func encodeComponent(_ text: String) -> String {
    var out = ""
    for scalar in text.unicodeScalars {
      let v = scalar.value
      let keep =
        (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) || (0x30...0x39).contains(v)
        || "-_.!~*'()".unicodeScalars.contains(scalar)
      if keep {
        out.unicodeScalars.append(scalar)
      } else {
        for byte in String(scalar).utf8 { out += String(format: "%%%02X", byte) }
      }
    }
    return out
  }

  /// JavaScript's `decodeURIComponent`; nil where it throws (a bad escape, bytes that are not UTF-8).
  public static func decodeComponent(_ text: String) -> String? {
    var out = ""
    var bytes: [UInt8] = []
    let c = Array(text.unicodeScalars)
    var i = 0
    func flush() -> Bool {
      if bytes.isEmpty { return true }
      guard let decoded = String(validating: bytes, as: UTF8.self) else { return false }
      out += decoded
      bytes = []
      return true
    }
    while i < c.count {
      if c[i] == "%" {
        guard i + 2 < c.count, let high = hexValue(c[i + 1]), let low = hexValue(c[i + 2]) else { return nil }
        bytes.append(UInt8(high * 16 + low))
        i += 3
        continue
      }
      guard flush() else { return nil }
      out.unicodeScalars.append(c[i])
      i += 1
    }
    return flush() ? out : nil
  }
}
