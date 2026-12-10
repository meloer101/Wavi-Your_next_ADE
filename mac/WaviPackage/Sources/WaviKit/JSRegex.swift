// JavaScript regular expressions as the TS reference runs them (no `u`, `s`, `y` flags): matched over UTF-16 units,
// `\s` is JavaScript's whitespace (JSText), `\d`, `\w` and `\b` are ASCII, `.` is any unit but a line terminator,
// `^` / `$` see \n, \r, U+2028 and U+2029 as line ends under `m`, and the match is the backtracking leftmost-first one
// with greedy quantifiers. Swift Regex works on grapheme clusters with Unicode classes and NSRegularExpression uses
// ICU's classes, line ends and case folding, so the TS sources are parsed and run here instead (check-commands.ts).
//
// Covers the syntax those sources use: literals and escapes, classes with ranges, `.`, `\d \D \s \S \w \W`, `^ $ \b \B`,
// groups (captures are not kept), `(?: )`, lookaheads, alternation and the quantifiers `* + ? {n} {n,} {n,m}` (lazy
// too). Anything else (backreferences, lookbehind, named groups) stops at parse: a programmer error the tests catch.
// Under `i` only ASCII literals are allowed: JavaScript's non-unicode case folding never maps a non-ASCII unit onto an
// ASCII one, so for ASCII literals it is exactly A–Z ↔ a–z.
//
// Speed without changing the result: a quantified single unit (`\s*`, `.*`) is a run whose end is looked up, not
// walked, and when the node after it must start with a known unit, backtracking only stops where that unit is (the
// other stops would fail at once). Searches skip start positions where the first node or a leading `^` cannot match.
// Without these, `^\s*Tests` over a 16 000-line output backtracks quadratically. Single-unit tests answer ASCII from a
// bitmap.

struct JSRegex: Sendable {
  private let root: Node
  private let multiline: Bool
  /// What a match must start with, when the first node that consumes is a single unit.
  private let startUnits: UnitClass?
  /// Every alternative starts with `^`.
  private let anchored: Bool
  private let runs: Int

  /// `flags` may hold `i`, `m` and `g` (`g` changes nothing here: `matches` is the global walk).
  init(_ source: String, flags: String = "") {
    precondition(flags.allSatisfy { "img".contains($0) }, "JSRegex: unsupported flags \(flags)")
    multiline = flags.contains("m")
    var parser = Parser(units: Array(source.utf16), ignoreCase: flags.contains("i"))
    root = Self.link(parser.parse())
    runs = parser.runs
    startUnits = Self.firstUnits(root)
    anchored = Self.startsAnchored(root)
  }

  /// `re.test(text)`.
  func test(_ text: String) -> Bool { test(Array(text.utf16)) }

  func test(_ units: [UInt16]) -> Bool { firstMatch(Matcher(self, units), from: 0) != nil }

  /// The first match starting at or after `from`, as `exec` with `lastIndex = from` finds it.
  func firstMatch(_ units: [UInt16], from: Int) -> Range<Int>? { firstMatch(Matcher(self, units), from: from) }

  private func firstMatch(_ matcher: Matcher, from: Int) -> Range<Int>? {
    let input = matcher.input
    var start = from
    while start <= input.count {
      defer { start += 1 }
      if anchored && start > 0 && !(multiline && isLineTerminator(input[start - 1])) {
        if !multiline { return nil }
        continue
      }
      if let units = startUnits, start == input.count || !units.contains(input[start]) { continue }
      var end = -1
      if matcher.match(
        root, start,
        { e in
          end = e
          return true
        })
      {
        return start..<end
      }
    }
    return nil
  }

  /// Every match of a global walk (`matchAll`, `replace(/…/g)`): after an empty match the walk moves on one unit.
  func matches(_ units: [UInt16]) -> [Range<Int>] {
    let matcher = Matcher(self, units)
    var out: [Range<Int>] = []
    var at = 0
    while at <= units.count, let range = firstMatch(matcher, from: at) {
      out.append(range)
      at = range.isEmpty ? range.upperBound + 1 : range.upperBound
    }
    return out
  }

  /// `units.replace(/…/g, '')`.
  func removingMatches(_ units: [UInt16]) -> [UInt16] {
    var out: [UInt16] = []
    var at = 0
    for range in matches(units) {
      out.append(contentsOf: units[at..<range.lowerBound])
      at = range.upperBound
    }
    out.append(contentsOf: units[at...])
    return out
  }
}

// MARK: - Syntax tree

extension JSRegex {
  fileprivate enum Node: Sendable {
    /// One unit: a literal, a class, `.`, `\d`.
    case oneOf(UnitClass)
    case lineStart
    case lineEnd
    case wordBoundary(negated: Bool)
    case sequence([Node])
    case alternation([Node])
    indirect case lookahead(Node, negated: Bool)
    indirect case repetition(Node, min: Int, max: Int?, greedy: Bool)
    /// A quantified single unit, numbered for the matcher's caches.
    case run(Run)
  }

  fileprivate struct Run: Sendable {
    let unit: UnitClass
    let min: Int
    let max: Int?
    let greedy: Bool
    let id: Int
    /// The units the node after the run must start with, when it must consume one (set by `link`).
    var next: UnitClass?
  }

  /// The units one node matches: ASCII from a bitmap, the rest by the literals and classes it was made of.
  fileprivate struct UnitClass: Sendable {
    private var ascii: (UInt64, UInt64) = (0, 0)
    private var literals: [UInt16] = []
    private var sets: [UnitSet] = []

    /// A literal; under `i`, A–Z and a–z match each other.
    init(unit: UInt16, ignoreCase: Bool) {
      literals = [unit]
      for u in UInt16(0)..<128 where ignoreCase ? folded(u) == folded(unit) : u == unit { mark(u) }
    }

    init(_ set: UnitSet) {
      sets = [set]
      for u in UInt16(0)..<128 where set.contains(u) { mark(u) }
    }

    private init() {}

    /// Matches what any of `classes` matches.
    static func union(_ classes: [UnitClass]) -> UnitClass {
      var out = UnitClass()
      for c in classes {
        out.ascii = (out.ascii.0 | c.ascii.0, out.ascii.1 | c.ascii.1)
        out.literals += c.literals
        out.sets += c.sets
      }
      return out
    }

    private mutating func mark(_ u: UInt16) {
      if u < 64 { ascii.0 |= 1 << u } else { ascii.1 |= 1 << (u - 64) }
    }

    func contains(_ unit: UInt16) -> Bool {
      if unit < 64 { return ascii.0 >> unit & 1 == 1 }
      if unit < 128 { return ascii.1 >> (unit - 64) & 1 == 1 }
      // Past ASCII, `i` changes nothing for the ASCII literals it allows.
      return literals.contains(unit) || sets.contains { $0.contains(unit) }
    }
  }

  /// A class (`[…]`, `\d`, `.`): one unit is in it or not.
  fileprivate struct UnitSet: Sendable {
    enum Item: Sendable {
      case range(UInt16, UInt16)
      case digit(negated: Bool)
      case space(negated: Bool)
      case word(negated: Bool)
    }

    var items: [Item]
    var negated: Bool

    func contains(_ unit: UInt16) -> Bool {
      let hit = items.contains { item in
        switch item {
        case .range(let low, let high): low <= unit && unit <= high
        case .digit(let negated): isDigit(unit) != negated
        case .space(let negated): JSText.isWhitespace(unit) != negated
        case .word(let negated): isWordUnit(unit) != negated
        }
      }
      return hit != negated
    }

    /// `.`: anything but a line terminator.
    static let dot = UnitSet(
      items: [.range(0x0A, 0x0A), .range(0x0D, 0x0D), .range(0x2028, 0x2029)], negated: true)
  }
}

private func isDigit(_ unit: UInt16) -> Bool { (0x30...0x39).contains(unit) }

private func isWordUnit(_ unit: UInt16) -> Bool { JSCheck.isAlnum(unit) || unit == 0x5F }

private func isLineTerminator(_ unit: UInt16) -> Bool {
  unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029
}

/// ASCII case folding, the whole of JavaScript's non-unicode `i` for ASCII literals.
private func folded(_ unit: UInt16) -> UInt16 { (0x61...0x7A).contains(unit) ? unit - 0x20 : unit }

// MARK: - Parsing

extension JSRegex {
  fileprivate struct Parser {
    let units: [UInt16]
    let ignoreCase: Bool
    var at = 0
    var runs = 0

    init(units: [UInt16], ignoreCase: Bool) {
      self.units = units
      self.ignoreCase = ignoreCase
    }

    private var source: String { JSText.string(units) }

    private func fail(_ why: String) -> Never { fatalError("JSRegex /\(source)/: \(why) at \(at)") }

    private var peek: UInt16? { at < units.count ? units[at] : nil }

    private mutating func take(_ unit: UInt16) -> Bool {
      guard peek == unit else { return false }
      at += 1
      return true
    }

    mutating func parse() -> Node {
      let node = disjunction()
      if at != units.count { fail("unbalanced )") }
      return node
    }

    private mutating func disjunction() -> Node {
      var alternatives = [alternative()]
      while take(0x7C) { alternatives.append(alternative()) }  // |
      return alternatives.count == 1 ? alternatives[0] : .alternation(alternatives)
    }

    private mutating func alternative() -> Node {
      var terms: [Node] = []
      while let unit = peek, unit != 0x7C, unit != 0x29 { terms.append(term()) }  // | )
      return terms.count == 1 ? terms[0] : .sequence(terms)
    }

    private mutating func term() -> Node {
      let unit = units[at]
      switch unit {
      case 0x5E:  // ^
        at += 1
        return .lineStart
      case 0x24:  // $
        at += 1
        return .lineEnd
      case 0x5C where at + 1 < units.count && (units[at + 1] == 0x62 || units[at + 1] == 0x42):  // \b \B
        at += 2
        return .wordBoundary(negated: units[at - 1] == 0x42)
      case 0x28 where at + 2 < units.count && units[at + 1] == 0x3F && (units[at + 2] == 0x3D || units[at + 2] == 0x21):
        // (?= (?!
        let negated = units[at + 2] == 0x21
        at += 3
        let inner = disjunction()
        if !take(0x29) { fail("unclosed lookahead") }
        return .lookahead(inner, negated: negated)
      default:
        return quantified(atom())
      }
    }

    private mutating func atom() -> Node {
      let unit = units[at]
      at += 1
      switch unit {
      case 0x2E: return .oneOf(UnitClass(.dot))  // .
      case 0x28:  // (
        if take(0x3F) {  // ?
          if !take(0x3A) { fail("unsupported group") }  // only (?:
        }
        let inner = disjunction()
        if !take(0x29) { fail("unclosed group") }
        return inner
      case 0x5B: return .oneOf(UnitClass(characterClass()))  // [
      case 0x5C:  // \
        switch escape() {
        case .unit(let u): return literal(u)
        case .item(let item): return .oneOf(UnitClass(UnitSet(items: [item], negated: false)))
        }
      case 0x2A, 0x2B, 0x3F, 0x7B, 0x7D, 0x5D: fail("unsupported literal")  // * + ? { } ]
      default: return literal(unit)
      }
    }

    private func literal(_ unit: UInt16) -> Node {
      if ignoreCase && unit >= 0x80 { fail("a non-ASCII literal under i") }
      return .oneOf(UnitClass(unit: unit, ignoreCase: ignoreCase))
    }

    private mutating func quantified(_ node: Node) -> Node {
      guard let unit = peek else { return node }
      var bounds: (Int, Int?)
      switch unit {
      case 0x2A: bounds = (0, nil)  // *
      case 0x2B: bounds = (1, nil)  // +
      case 0x3F: bounds = (0, 1)  // ?
      case 0x7B:  // {n}, {n,}, {n,m}
        at += 1
        let low = number()
        var high: Int? = low
        if take(0x2C) { high = peek == 0x7D ? nil : number() }
        if peek != 0x7D { fail("bad {} quantifier") }
        bounds = (low, high)
      default: return node
      }
      at += 1
      let greedy = !take(0x3F)
      switch node {
      case .oneOf(let unit):
        runs += 1
        return .run(Run(unit: unit, min: bounds.0, max: bounds.1, greedy: greedy, id: runs - 1))
      default:
        return .repetition(node, min: bounds.0, max: bounds.1, greedy: greedy)
      }
    }

    private mutating func number() -> Int {
      var value = 0
      var digits = 0
      while let unit = peek, isDigit(unit) {
        value = value * 10 + Int(unit - 0x30)
        digits += 1
        at += 1
      }
      if digits == 0 { fail("expected a number") }
      return value
    }

    private enum Escaped {
      case unit(UInt16)
      case item(UnitSet.Item)
    }

    /// After a `\`.
    private mutating func escape(inClass: Bool = false) -> Escaped {
      guard let unit = peek else { fail("trailing \\") }
      at += 1
      switch unit {
      case 0x64: return .item(.digit(negated: false))  // d
      case 0x44: return .item(.digit(negated: true))  // D
      case 0x73: return .item(.space(negated: false))  // s
      case 0x53: return .item(.space(negated: true))  // S
      case 0x77: return .item(.word(negated: false))  // w
      case 0x57: return .item(.word(negated: true))  // W
      case 0x74: return .unit(0x09)  // t
      case 0x6E: return .unit(0x0A)  // n
      case 0x72: return .unit(0x0D)  // r
      case 0x76: return .unit(0x0B)  // v
      case 0x66: return .unit(0x0C)  // f
      case 0x62 where inClass: return .unit(0x08)  // [\b]
      case 0x78: return .unit(hex(2))  // xHH
      case 0x75: return .unit(hex(4))  // uHHHH
      case 0x30 where !(peek.map(isDigit) ?? false): return .unit(0)  // \0
      default:
        // Identity escapes of syntax characters (`\.`, `\[`, `\\`, `\/`, `\-`); letters and digits mean something else.
        if JSCheck.isAlnum(unit) || unit == 0x5F { fail("unsupported escape") }
        return .unit(unit)
      }
    }

    private mutating func hex(_ count: Int) -> UInt16 {
      var value: UInt16 = 0
      for _ in 0..<count {
        guard let unit = peek, let digit = hexDigit(unit) else { fail("bad hex escape") }
        value = value * 16 + digit
        at += 1
      }
      return value
    }

    private func hexDigit(_ unit: UInt16) -> UInt16? {
      switch unit {
      case 0x30...0x39: unit - 0x30
      case 0x41...0x46: unit - 0x41 + 10
      case 0x61...0x66: unit - 0x61 + 10
      default: nil
      }
    }

    /// After a `[`.
    private mutating func characterClass() -> UnitSet {
      if ignoreCase { fail("a class under i") }
      let negated = take(0x5E)  // ^
      var items: [UnitSet.Item] = []
      while true {
        guard let unit = peek else { fail("unclosed class") }
        if unit == 0x5D {  // ]
          at += 1
          return UnitSet(items: items, negated: negated)
        }
        let low = classAtom()
        // `a-z`; a `-` first, last or after a range is itself.
        if case .unit(let from) = low, peek == 0x2D, at + 1 < units.count, units[at + 1] != 0x5D {
          at += 1
          guard case .unit(let to) = classAtom(), from <= to else { fail("bad class range") }
          items.append(.range(from, to))
          continue
        }
        switch low {
        case .unit(let u): items.append(.range(u, u))
        case .item(let item): items.append(item)
        }
      }
    }

    private mutating func classAtom() -> Escaped {
      let unit = units[at]
      at += 1
      return unit == 0x5C ? escape(inClass: true) : .unit(unit)
    }
  }
}

// MARK: - Hints

extension JSRegex {
  /// Sets each run's `next` from the node after it in its sequence.
  fileprivate static func link(_ node: Node) -> Node {
    switch node {
    case .sequence(let nodes):
      var linked = nodes.map(link)
      for i in linked.indices.dropLast() {
        if case .run(var run) = linked[i] {
          run.next = firstUnits(.sequence(Array(linked[(i + 1)...])))
          linked[i] = .run(run)
        }
      }
      return .sequence(linked)
    case .alternation(let nodes): return .alternation(nodes.map(link))
    case .lookahead(let inner, let negated): return .lookahead(link(inner), negated: negated)
    case .repetition(let inner, let min, let max, let greedy):
      return .repetition(link(inner), min: min, max: max, greedy: greedy)
    default: return node
    }
  }

  /// The units the first consumed unit must be in, when the node cannot match without consuming one.
  fileprivate static func firstUnits(_ node: Node) -> UnitClass? {
    switch node {
    case .oneOf(let unit): return unit
    case .run(let run): return run.min >= 1 ? run.unit : nil
    case .repetition(let inner, let min, _, _): return min >= 1 ? firstUnits(inner) : nil
    case .sequence(let nodes):
      // Assertions consume nothing: the first unit is the first consuming node's.
      guard let consuming = nodes.first(where: { !isAssertion($0) }) else { return nil }
      return firstUnits(consuming)
    case .alternation(let nodes):
      var all: [UnitClass] = []
      for alternative in nodes {
        guard let units = firstUnits(alternative) else { return nil }
        all.append(units)
      }
      return .union(all)
    case .lineStart, .lineEnd, .wordBoundary, .lookahead: return nil
    }
  }

  private static func isAssertion(_ node: Node) -> Bool {
    switch node {
    case .lineStart, .lineEnd, .wordBoundary, .lookahead: true
    default: false
    }
  }

  fileprivate static func startsAnchored(_ node: Node) -> Bool {
    switch node {
    case .lineStart: true
    case .sequence(let nodes): nodes.first.map(startsAnchored) ?? false
    case .alternation(let nodes): nodes.allSatisfy(startsAnchored)
    default: false
    }
  }
}

// MARK: - Matching

extension JSRegex {
  /// Backtracking by continuation: `match` calls `next` with each end the node can reach, in JavaScript's order, and
  /// stops at the first `true`. One matcher serves every search over the same input, so its caches carry over.
  fileprivate final class Matcher {
    let input: [UInt16]
    let multiline: Bool
    /// Per run: where the run that covers each position ends.
    private var runEnds: [[Int]?]
    /// Per run with a `next`: the last position at or before each one whose unit can start the next node (-1: none).
    private var stops: [[Int]?]

    init(_ regex: JSRegex, _ input: [UInt16]) {
      self.input = input
      multiline = regex.multiline
      runEnds = Array(repeating: nil, count: regex.runs)
      stops = Array(repeating: nil, count: regex.runs)
    }

    func match(_ node: Node, _ at: Int, _ next: (Int) -> Bool) -> Bool {
      switch node {
      case .oneOf(let unit):
        return at < input.count && unit.contains(input[at]) && next(at + 1)
      case .lineStart:
        return (at == 0 || (multiline && isLineTerminator(input[at - 1]))) && next(at)
      case .lineEnd:
        return (at == input.count || (multiline && isLineTerminator(input[at]))) && next(at)
      case .wordBoundary(let negated):
        let before = at > 0 && isWordUnit(input[at - 1])
        let after = at < input.count && isWordUnit(input[at])
        return ((before != after) != negated) && next(at)
      case .sequence(let nodes):
        return sequence(nodes[...], at, next)
      case .alternation(let nodes):
        return nodes.contains { match($0, at, next) }
      case .lookahead(let inner, let negated):
        // Atomic: once the inside matched, the outside does not backtrack into it.
        let found = match(inner, at) { _ in true }
        return found != negated && next(at)
      case .run(let run):
        return repeatUnits(run, at, next)
      case .repetition(let inner, let min, let max, let greedy):
        return repeatNode(inner, min, max, greedy, count: 0, at, next)
      }
    }

    private func sequence(_ nodes: ArraySlice<Node>, _ at: Int, _ next: (Int) -> Bool) -> Bool {
      guard let first = nodes.first else { return next(at) }
      return match(first, at) { end in sequence(nodes.dropFirst(), end, next) }
    }

    /// A run, greedy from its longest, lazy from its shortest; a greedy run with a `next` only tries the ends where
    /// that next unit is.
    private func repeatUnits(_ run: Run, _ at: Int, _ next: (Int) -> Bool) -> Bool {
      let ends = runEnds[run.id] ?? computeRunEnds(run)
      let count = Swift.min(ends[at] - at, run.max ?? Int.max)
      guard count >= run.min else { return false }
      let low = at + run.min
      let high = at + count
      guard run.greedy else { return (low...high).contains { next($0) } }
      guard run.next != nil, !input.isEmpty else {
        return stride(from: high, through: low, by: -1).contains { next($0) }
      }
      let stops = self.stops[run.id] ?? computeStops(run)
      var stop = stops[Swift.min(high, input.count - 1)]
      while stop >= low {
        if next(stop) { return true }
        stop = stop > 0 ? stops[stop - 1] : -1
      }
      return false
    }

    private func computeRunEnds(_ run: Run) -> [Int] {
      var ends = [Int](repeating: input.count, count: input.count + 1)
      for p in stride(from: input.count - 1, through: 0, by: -1) {
        ends[p] = run.unit.contains(input[p]) ? ends[p + 1] : p
      }
      runEnds[run.id] = ends
      return ends
    }

    private func computeStops(_ run: Run) -> [Int] {
      var stops = [Int](repeating: -1, count: input.count)
      var last = -1
      for p in input.indices {
        if run.next?.contains(input[p]) == true { last = p }
        stops[p] = last
      }
      self.stops[run.id] = stops
      return stops
    }

    /// ECMAScript's RepeatMatcher: past the minimum, an iteration that matched nothing fails.
    private func repeatNode(
      _ node: Node, _ min: Int, _ max: Int?, _ greedy: Bool, count: Int, _ at: Int, _ next: (Int) -> Bool
    ) -> Bool {
      if max == count { return next(at) }
      if count < min {
        return match(node, at) { end in repeatNode(node, min, max, greedy, count: count + 1, end, next) }
      }
      if greedy {
        return match(node, at) { end in end != at && repeatNode(node, min, max, greedy, count: count + 1, end, next) }
          || next(at)
      }
      return next(at)
        || match(node, at) { end in end != at && repeatNode(node, min, max, greedy, count: count + 1, end, next) }
    }
  }
}
