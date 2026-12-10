// Rendered Markdown in the Files preview (src/renderer/panels/files/markdown-model.ts): which files render, where a link
// in one goes, heading anchors. Pure. Replays Vectors/markdown-model.json (markdown-model.vectors.test.ts).

/// Where a link in a Markdown file points.
public enum MarkdownHref: Hashable, Sendable {
  case url(String)
  /// A heading of this file, by its slug.
  case anchor(String)
  /// Relative to the worktree root, not yet checked to exist; `line` from a `#L42` fragment.
  case file(path: String, line: Int?)
}

public enum MarkdownModel {
  /// /\.(md|markdown|mdown|mkd)$/i
  public static func isMarkdownPath(_ path: String) -> Bool {
    let lower = path.asciiLowercased
    return [".md", ".markdown", ".mdown", ".mkd"].contains { lower.hasSuffix($0) }
  }

  /// Where `href` in the file at `from` (relative to the root) points; nil for what the preview does not open.
  public static func resolveHref(_ href: String, from: String) -> MarkdownHref? {
    let value = href.jsTrimmed
    if value.isEmpty { return nil }
    if hasScheme(value, onlyHTTP: true) { return .url(value) }
    // mailto:, file:, javascript:, a protocol-relative //host … stay closed.
    if hasScheme(value, onlyHTTP: false) || value.hasPrefix("//") { return nil }
    let hash = value.firstIndex(of: "#")
    let fragment = hash.map { String(value[value.index(after: $0)...]) } ?? ""
    var target = hash.map { String(value[..<$0]) } ?? value
    if let query = target.firstIndex(of: "?") { target = String(target[..<query]) }
    if target.isEmpty { return fragment.isEmpty ? nil : .anchor(decode(fragment)) }
    guard let path = join(target.hasPrefix("/") ? "" : parentDir(from), decode(target)), !path.isEmpty else {
      return nil
    }
    return .file(path: path, line: lineOf(fragment))
  }

  /// `src` of an image as a path inside the worktree; nil for remote, data and escaping ones.
  public static func imagePath(_ src: String, from: String) -> String? {
    if case .file(let path, _) = resolveHref(src, from: from) { return path }
    return nil
  }

  /// GitHub's heading anchor: lower case, punctuation dropped, spaces to hyphens (letters of any script kept).
  public static func headingSlug(_ text: String) -> String {
    var out = String.UnicodeScalarView()
    for scalar in jsLowercased(text.jsTrimmed).unicodeScalars {
      if isJSSpace(scalar) {
        out.append("-")
      } else if scalar == "_" || scalar == "-" || isLetterNumberOrMark(scalar) {
        out.append(scalar)
      }
    }
    return String(out)
  }

  // MARK: Helpers

  /// String.prototype.toLowerCase: each code point's full lowercase mapping, and Σ as ς at the end of a word (Unicode's
  /// Final_Sigma: a cased letter before it, none after it, case-ignorable ones skipped).
  static func jsLowercased(_ text: String) -> String {
    let scalars = Array(text.unicodeScalars)
    func cased(_ range: some Sequence<Int>) -> Bool {
      for i in range {
        let properties = scalars[i].properties
        if properties.isCaseIgnorable { continue }
        return properties.isCased
      }
      return false
    }
    var out = ""
    for (i, scalar) in scalars.enumerated() {
      if scalar == "\u{03A3}" && cased((0..<i).reversed()) && !cased((i + 1)..<scalars.count) {
        out.unicodeScalars.append("\u{03C2}")
      } else {
        out += scalar.properties.lowercaseMapping
      }
    }
    return out
  }

  /// /^https?:\/\//i, or with `onlyHTTP` false /^[a-z][a-z0-9+.-]*:/i.
  private static func hasScheme(_ value: String, onlyHTTP: Bool) -> Bool {
    let lower = value.asciiLowercased
    if onlyHTTP { return lower.hasPrefix("http://") || lower.hasPrefix("https://") }
    let scalars = Array(lower.unicodeScalars)
    guard let first = scalars.first, ("a"..."z").contains(first) else { return false }
    for scalar in scalars.dropFirst() {
      if scalar == ":" { return true }
      let allowed =
        ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) || "+.-".unicodeScalars.contains(scalar)
      if !allowed { return false }
    }
    return false
  }

  /// /^L(\d+)/ on the fragment.
  private static func lineOf(_ fragment: String) -> Int? {
    guard fragment.hasPrefix("L") else { return nil }
    let digits = fragment.dropFirst().prefix { ("0"..."9").contains($0) }
    return digits.isEmpty ? nil : Int(digits)
  }

  private static func parentDir(_ path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return "" }
    return String(path[..<slash])
  }

  /// `dir` + `rel` with `.` and `..` resolved; nil when it climbs out of the root.
  private static func join(_ dir: String, _ rel: String) -> String? {
    var parts = dir.isEmpty ? [] : dir.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    for part in rel.split(separator: "/", omittingEmptySubsequences: false) {
      if part.isEmpty || part == "." { continue }
      if part == ".." {
        if parts.isEmpty { return nil }
        parts.removeLast()
      } else {
        parts.append(String(part))
      }
    }
    return parts.joined(separator: "/")
  }

  /// decodeURIComponent, or the text as it is when that throws.
  private static func decode(_ text: String) -> String {
    text.removingPercentEncodingJS ?? text
  }

  /// JavaScript's \s: WhiteSpace and LineTerminator.
  private static func isJSSpace(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
    default: false
    }
  }

  /// \p{L}, \p{N}, \p{M}.
  private static func isLetterNumberOrMark(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber,
      .letterNumber, .otherNumber, .nonspacingMark, .spacingMark, .enclosingMark:
      true
    default: false
    }
  }
}

extension String {
  /// decodeURIComponent: every %XX decoded as UTF-8; nil where JavaScript throws (a malformed escape or bytes that
  /// are not UTF-8).
  fileprivate var removingPercentEncodingJS: String? {
    guard contains("%") else { return self }
    var bytes: [UInt8] = []
    var units = Array(utf8)[...]
    while let byte = units.popFirst() {
      if byte != UInt8(ascii: "%") {
        bytes.append(byte)
        continue
      }
      guard units.count >= 2, let high = hex(units.popFirst()!), let low = hex(units.popFirst()!) else { return nil }
      bytes.append(high << 4 | low)
    }
    return String(validating: bytes, as: UTF8.self)
  }
}

private func hex(_ byte: UInt8) -> UInt8? {
  switch byte {
  case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
  case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
  case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
  default: nil
  }
}
