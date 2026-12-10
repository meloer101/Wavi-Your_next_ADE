// The ⌘K palette's fuzzy matcher and ranking, ported from the Electron app's src/renderer/command-palette/match.ts and
// entries.ts (rankEntries, stepIndex). Matching is per character, so "结页" finds "结算页性能优化" without pinyin.
//
// A query splits on whitespace into tokens. Every token must match at least one field; the score is the sum of each
// token's best field score times that field's weight. Per token and field there are two tiers: a contiguous substring
// (strong) and an in-order subsequence with a tight span (weak, only for tokens of 2+ characters).
import Foundation

struct MatchField {
  /// Stable key the highlight ranges are reported under.
  let key: String
  let text: String
  /// Multiplier for this field's score (title > project > action …).
  let weight: Double
}

struct FieldMatch {
  let score: Double
  /// Half-open character ranges per field key, sorted and merged. Only fields that won a token appear.
  let ranges: [String: [Range<Int>]]
}

enum PaletteMatch {
  private struct TokenMatch {
    let score: Double
    let ranges: [Range<Int>]
  }

  /// Lowercases without changing length (the few characters that expand keep their original form).
  private static func fold(_ text: String) -> [Character] {
    let lower = text.lowercased()
    return lower.count == text.count ? Array(lower) : Array(text)
  }

  private static func startsWord(_ text: [Character], _ index: Int) -> Bool {
    index == 0 || !(text[index - 1].isLetter || text[index - 1].isNumber)
  }

  private static func matchSubstring(_ token: [Character], _ text: [Character]) -> TokenMatch? {
    guard token.count <= text.count else { return nil }
    var best: TokenMatch?
    for at in 0...(text.count - token.count) where text[at..<(at + token.count)].elementsEqual(token) {
      var score = 100 + (20 * Double(token.count) / Double(text.count)).rounded() - Double(min(at, 20)) * 0.5
      if at == 0 {
        score += 50
      } else if startsWord(text, at) {
        score += 30
      }
      if best == nil || score > best!.score { best = TokenMatch(score: score, ranges: [at..<(at + token.count)]) }
    }
    return best
  }

  private static func matchSubsequence(_ token: [Character], _ text: [Character]) -> TokenMatch? {
    guard token.count >= 2 else { return nil }
    let maxSpan = token.count * 2 + 2
    var best: (span: Int, positions: [Int])?
    for start in text.indices where text[start] == token[0] {
      var positions = [start]
      var from = start + 1
      for character in token.dropFirst() {
        guard let found = text[from...].firstIndex(of: character) else { break }
        positions.append(found)
        from = found + 1
      }
      if positions.count < token.count { break }  // later starts cannot do better
      let span = positions[positions.count - 1] - start + 1
      if span <= maxSpan && (best == nil || span < best!.span) { best = (span, positions) }
    }
    guard let best else { return nil }
    let gaps = best.span - token.count
    var ranges: [Range<Int>] = []
    for position in best.positions {
      if let last = ranges.last, last.upperBound == position {
        ranges[ranges.count - 1] = last.lowerBound..<(position + 1)
      } else {
        ranges.append(position..<(position + 1))
      }
    }
    let score = max(5, 40 - Double(gaps) * 3 + (startsWord(text, best.positions[0]) ? 8 : 0))
    return TokenMatch(score: score, ranges: ranges)
  }

  private static func mergeRanges(_ ranges: [Range<Int>]) -> [Range<Int>] {
    var out: [Range<Int>] = []
    for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
      if let last = out.last, range.lowerBound <= last.upperBound {
        out[out.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
      } else {
        out.append(range)
      }
    }
    return out
  }

  static func tokenize(_ query: String) -> [String] {
    String(fold(query)).split(whereSeparator: \.isWhitespace).map(String.init)
  }

  /// Nil when any token matches no field. An empty query matches everything with score 0.
  static func matchFields(_ query: String, _ fields: [MatchField]) -> FieldMatch? {
    let tokens = tokenize(query).map { Array($0) }
    if tokens.isEmpty { return FieldMatch(score: 0, ranges: [:]) }
    let folded = fields.map { ($0, fold($0.text)) }
    var score = 0.0
    var collected: [String: [Range<Int>]] = [:]
    for token in tokens {
      var best: (score: Double, key: String, ranges: [Range<Int>])?
      for (field, text) in folded where !text.isEmpty {
        guard let match = matchSubstring(token, text) ?? matchSubsequence(token, text) else { continue }
        let weighted = match.score * field.weight
        if best == nil || weighted > best!.score { best = (weighted, field.key, match.ranges) }
      }
      guard let best else { return nil }
      score += best.score
      collected[best.key, default: []] += best.ranges
    }
    return FieldMatch(score: score, ranges: collected.mapValues(mergeRanges))
  }

  /// Filters and orders entries for a query. Entries stay grouped by section; the section holding the best match
  /// comes first (ties and the empty query: sessions first), so ⏎ always runs the best hit. Within a section the better
  /// match comes first and ties keep the incoming order.
  static func rank(_ entries: [PaletteEntry], _ query: String) -> [RankedEntry] {
    let ranked = entries.compactMap { entry in
      matchFields(query, entry.fields).map { RankedEntry(entry: entry, score: $0.score, ranges: $0.ranges) }
    }
    var best: [PaletteSection: Double] = [:]
    for item in ranked { best[item.entry.section] = max(best[item.entry.section] ?? -1, item.score) }
    return ranked.enumerated().sorted { a, b in
      let (x, y) = (a.element, b.element)
      if x.entry.section != y.entry.section {
        let (bx, by) = (best[x.entry.section] ?? -1, best[y.entry.section] ?? -1)
        return bx != by ? bx > by : x.entry.section.rawValue < y.entry.section.rawValue
      }
      return x.score != y.score ? x.score > y.score : a.offset < b.offset
    }.map(\.element)
  }

  /// Moves the selection, stopping at both ends (↑ on the first row must not land on the last); with no results 0.
  static func step(_ index: Int, count: Int, by direction: Int) -> Int {
    count <= 0 ? 0 : min(count - 1, max(0, index + direction))
  }
}
