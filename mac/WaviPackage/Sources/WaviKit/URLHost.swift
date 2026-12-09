// `new URL(input).host` of the WHATWG URL Standard (https://url.spec.whatwg.org/), which current-action.ts uses for
// WebFetch lines: the parts of the basic URL parser that decide the host and port of an absolute URL. Foundation's URL
// follows RFC 3986 and gives other answers (case, default ports, IPv4 / IPv6 forms), so this is written out. Non-ASCII
// domains go through Foundation's IDNA (URLComponents.encodedHost) for the UTS #46 step.
import Foundation

enum URLHost {
  /// The host and non-default port, or nil where JavaScript's parser throws or the host is empty.
  static func host(of input: String) -> String? {
    var scalars = Array(input.unicodeScalars)
    // Leading and trailing C0 controls and spaces are dropped, tabs and newlines anywhere.
    guard let first = scalars.firstIndex(where: { $0.value > 0x20 }),
      let last = scalars.lastIndex(where: { $0.value > 0x20 })
    else { return nil }
    scalars = scalars[first...last].filter { !["\t", "\n", "\r"].contains($0) }

    guard let colon = scalars.firstIndex(of: ":"), colon > 0, scalars[0].isASCIIAlpha,
      scalars[1..<colon].allSatisfy({ $0.isASCIIAlphanumeric || "+-.".unicodeScalars.contains($0) })
    else { return nil }
    let scheme = String(String.UnicodeScalarView(scalars[..<colon])).lowercased()
    var rest = scalars[(colon + 1)...]
    let isSlash: (Unicode.Scalar) -> Bool = { $0 == "/" || $0 == "\\" }

    let special = ["ftp": 21, "http": 80, "https": 443, "ws": 80, "wss": 443]
    if scheme == "file" {
      guard rest.count >= 2, isSlash(rest[rest.startIndex]), isSlash(rest[rest.startIndex + 1]) else {
        return nil
      }
      rest = rest.dropFirst(2)
      let authority = rest.prefix(while: { !isSlash($0) && $0 != "?" && $0 != "#" })
      guard !authority.isEmpty, let host = domain(authority), host != "localhost" else { return nil }
      return host
    }
    if let defaultPort = special[scheme] {
      rest = rest.drop(while: isSlash)
      let authority = rest.prefix(while: { !isSlash($0) && $0 != "?" && $0 != "#" })
      guard let (hostPart, port) = splitAuthority(authority), !hostPart.isEmpty else { return nil }
      guard let host = hostPart.first == "[" ? bracketed(hostPart) : domain(hostPart) else { return nil }
      return port == nil || port == defaultPort ? host : "\(host):\(port!)"
    }
    // Any other scheme has a host only after "//", and keeps it as written (an opaque host).
    guard rest.starts(with: ["/", "/"]) else { return nil }
    let authority = rest.dropFirst(2).prefix(while: { $0 != "/" && $0 != "?" && $0 != "#" })
    guard let (hostPart, port) = splitAuthority(authority), !hostPart.isEmpty else { return nil }
    guard let host = hostPart.first == "[" ? bracketed(hostPart) : opaque(hostPart) else { return nil }
    return port.map { "\(host):\($0)" } ?? host
  }

  /// Host and port after the last "@"; nil for a port that is not a number up to 65535.
  private static func splitAuthority(_ authority: ArraySlice<Unicode.Scalar>) -> (
    ArraySlice<Unicode.Scalar>, Int?
  )? {
    let hostPort = authority.lastIndex(of: "@").map { authority[($0 + 1)...] } ?? authority
    var inBrackets = false
    for index in hostPort.indices {
      let c = hostPort[index]
      if c == "[" { inBrackets = true }
      if c == "]" { inBrackets = false }
      if c == ":" && !inBrackets {
        let digits = hostPort[(index + 1)...]
        if digits.isEmpty { return (hostPort[..<index], nil) }
        guard digits.allSatisfy({ $0.isASCIIDigit }) else { return nil }
        let port = digits.reduce(0) { min($0 * 10 + Int($1.value - 0x30), 65536) }
        return port > 65535 ? nil : (hostPort[..<index], port)
      }
    }
    return (hostPort, nil)
  }

  private static func bracketed(_ host: ArraySlice<Unicode.Scalar>) -> String? {
    guard host.last == "]", host.count >= 2, let address = ipv6(host.dropFirst().dropLast()) else {
      return nil
    }
    return "[\(serializeIPv6(address))]"
  }

  private static let forbiddenHost: Set<Unicode.Scalar> = [
    "\0", "\t", "\n", "\r", " ", "#", "/", ":", "<", ">", "?", "@", "[", "\\", "]", "^", "|",
  ]

  /// A special scheme's host: percent-decoded, IDNA, forbidden code points refused, IPv4 normalised.
  private static func domain(_ host: ArraySlice<Unicode.Scalar>) -> String? {
    let decoded = String(decoding: percentDecode(Array(String(String.UnicodeScalarView(host)).utf8)), as: UTF8.self)
    let ascii: String
    if decoded.unicodeScalars.allSatisfy(\.isASCII) {
      ascii = decoded.lowercased()
    } else {
      guard let encoded = URLComponents(string: "http://\(decoded)/")?.encodedHost else { return nil }
      ascii = encoded.lowercased()
    }
    if ascii.isEmpty
      || ascii.unicodeScalars.contains(where: {
        forbiddenHost.contains($0) || $0.value <= 0x1F || $0 == "%" || $0.value == 0x7F
      })
    {
      return nil
    }
    guard endsInANumber(ascii) else { return ascii }
    return ipv4(ascii).map { n in (0..<4).map { String((n >> (24 - 8 * $0)) & 0xFF) }.joined(separator: ".") }
  }

  private static func opaque(_ host: ArraySlice<Unicode.Scalar>) -> String? {
    guard !host.contains(where: forbiddenHost.contains) else { return nil }
    var out = ""
    for scalar in host {
      if scalar.value > 0x1F && scalar.value < 0x7F {
        out.unicodeScalars.append(scalar)
      } else {
        for byte in String(scalar).utf8 { out += String(format: "%%%02X", byte) }
      }
    }
    return out
  }

  private static func percentDecode(_ bytes: [UInt8]) -> [UInt8] {
    func hex(_ b: UInt8) -> UInt8? {
      switch b {
      case 0x30...0x39: b - 0x30
      case 0x41...0x46: b - 0x37
      case 0x61...0x66: b - 0x57
      default: nil
      }
    }
    var out: [UInt8] = []
    var i = 0
    while i < bytes.count {
      if bytes[i] == 0x25, i + 2 < bytes.count, let high = hex(bytes[i + 1]), let low = hex(bytes[i + 2]) {
        out.append(high << 4 | low)
        i += 3
      } else {
        out.append(bytes[i])
        i += 1
      }
    }
    return out
  }

  // MARK: IPv4 (URL Standard §3.5)

  private static func labels(_ host: String) -> [Substring] {
    var parts = host.split(separator: ".", omittingEmptySubsequences: false)
    if parts.count > 1, parts.last == "" { parts.removeLast() }
    return parts
  }

  private static func endsInANumber(_ host: String) -> Bool {
    guard let last = labels(host).last, !last.isEmpty else { return false }
    return last.unicodeScalars.allSatisfy(\.isASCIIDigit) || ipv4Number(last) != nil
  }

  private static func ipv4Number(_ part: Substring) -> UInt64? {
    guard !part.isEmpty else { return nil }
    var digits = part
    var radix: UInt64 = 10
    if digits.count >= 2, digits.hasPrefix("0x") || digits.hasPrefix("0X") {
      digits = digits.dropFirst(2)
      radix = 16
    } else if digits.count >= 2, digits.hasPrefix("0") {
      digits = digits.dropFirst()
      radix = 8
    }
    var value: UInt64 = 0
    for c in digits.unicodeScalars {
      guard let d = c.hexValue.map(UInt64.init), d < radix else { return nil }
      // Saturates: anything this large is refused by the range check anyway.
      value = min(value * radix + d, 1 << 40)
    }
    return value
  }

  private static func ipv4(_ host: String) -> UInt32? {
    let parts = labels(host)
    guard parts.count <= 4 else { return nil }
    var numbers: [UInt64] = []
    for part in parts {
      guard let n = ipv4Number(part) else { return nil }
      numbers.append(n)
    }
    guard numbers.dropLast().allSatisfy({ $0 <= 255 }), let last = numbers.last,
      last < 1 << (8 * (5 - UInt64(numbers.count)))
    else { return nil }
    var address = last
    for (i, n) in numbers.dropLast().enumerated() { address += n << (8 * (3 - UInt64(i))) }
    return UInt32(address)
  }

  // MARK: IPv6 (URL Standard §3.5)

  private static func ipv6(_ input: ArraySlice<Unicode.Scalar>) -> [UInt16]? {
    let c = Array(input)
    var address = [UInt16](repeating: 0, count: 8)
    var piece = 0
    var compress: Int?
    var p = 0
    func at(_ i: Int) -> Unicode.Scalar? { i < c.count ? c[i] : nil }
    if at(p) == ":" {
      guard at(p + 1) == ":" else { return nil }
      p += 2
      piece += 1
      compress = piece
    }
    while at(p) != nil {
      guard piece < 8 else { return nil }
      if at(p) == ":" {
        guard compress == nil else { return nil }
        p += 1
        piece += 1
        compress = piece
        continue
      }
      var value = 0
      var length = 0
      while length < 4, let s = at(p), s.hexValue != nil {
        value = value * 16 + s.hexValue!
        p += 1
        length += 1
      }
      if at(p) == "." {
        guard length > 0, piece <= 6 else { return nil }
        p -= length
        var numbersSeen = 0
        while at(p) != nil {
          if numbersSeen > 0 {
            guard at(p) == ".", numbersSeen < 4 else { return nil }
            p += 1
          }
          guard let s = at(p), s.isASCIIDigit else { return nil }
          var part: Int?
          while let s = at(p), s.isASCIIDigit {
            let n = Int(s.value - 0x30)
            if part == 0 { return nil }
            part = (part ?? 0) * 10 + n
            if part! > 255 { return nil }
            p += 1
          }
          address[piece] = address[piece] &* 0x100 &+ UInt16(part!)
          numbersSeen += 1
          if numbersSeen == 2 || numbersSeen == 4 { piece += 1 }
        }
        guard numbersSeen == 4 else { return nil }
        break
      } else if at(p) == ":" {
        p += 1
        guard at(p) != nil else { return nil }
      } else if at(p) != nil {
        return nil
      }
      address[piece] = UInt16(value)
      piece += 1
    }
    if let compress {
      var swaps = piece - compress
      piece = 7
      while piece != 0 && swaps > 0 {
        address.swapAt(piece, compress + swaps - 1)
        piece -= 1
        swaps -= 1
      }
    } else if piece != 8 {
      return nil
    }
    return address
  }

  private static func serializeIPv6(_ address: [UInt16]) -> String {
    // The first longest run of two or more zero pieces becomes "::".
    var compress: Int?
    var best = 1
    var i = 0
    while i < 8 {
      var j = i
      while j < 8 && address[j] == 0 { j += 1 }
      if j - i > best {
        best = j - i
        compress = i
      }
      i = max(j, i + 1)
    }
    var out = ""
    var ignoreZero = false
    for index in 0..<8 {
      if ignoreZero && address[index] == 0 { continue }
      ignoreZero = false
      if compress == index {
        out += index == 0 ? "::" : ":"
        ignoreZero = true
        continue
      }
      out += String(address[index], radix: 16)
      if index != 7 { out += ":" }
    }
    return out
  }
}

extension Unicode.Scalar {
  fileprivate var isASCIIAlpha: Bool { (0x41...0x5A).contains(value) || (0x61...0x7A).contains(value) }
  fileprivate var isASCIIDigit: Bool { (0x30...0x39).contains(value) }
  fileprivate var isASCIIAlphanumeric: Bool { isASCIIAlpha || isASCIIDigit }
  fileprivate var hexValue: Int? {
    switch value {
    case 0x30...0x39: Int(value - 0x30)
    case 0x41...0x46: Int(value - 0x37)
    case 0x61...0x66: Int(value - 0x57)
    default: nil
    }
  }
}
