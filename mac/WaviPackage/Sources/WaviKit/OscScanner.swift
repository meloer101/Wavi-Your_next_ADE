// Finds one OSC number's sequences (`ESC ] <code> ; payload BEL|ST`) in a PTY output stream that arrives in chunks: a
// sequence may span chunks. Everything else passes by untouched; this only watches. A payload longer than `maxPayload`
// UTF-16 units is dropped whole. Used for OSC 7501 (ProgramStatusScanner) and the launch script's OSC 7771 marker
// (AgentLaunch.markerOsc). Pure.

public struct OscScanner: Sendable {
  private static let esc: UInt16 = 0x1B
  private static let bel: UInt16 = 0x07
  private static let backslash = UInt16(UInt8(ascii: "\\"))

  private let intro: [UInt16]
  private let introBytes: [UInt8]
  private let maxPayload: Int
  private var pending: [UInt16] = []

  public init(code: Int, maxPayload: Int) {
    intro = Array("\u{1B}]\(code);".utf16)
    introBytes = Array("\u{1B}]\(code);".utf8)
    self.maxPayload = maxPayload
  }

  /// The payloads of the complete sequences in this chunk, in order.
  public mutating func feed(_ chunk: String) -> [ArraySlice<UInt16>] {
    // Most output, a TUI's escapes included, holds no introducer of this code: nothing to find, nothing to keep.
    if pending.isEmpty && !mayHold(chunk) { return [] }
    var found: [ArraySlice<UInt16>] = []
    let text = pending + chunk.utf16
    pending = []
    var from = 0
    while true {
      guard let start = Self.find(intro, in: text, from: from) else {
        // Keep a tail that could be the start of an introducer split across chunks.
        let rest = text[from...]
        for n in stride(from: min(rest.count, intro.count - 1), to: 0, by: -1)
        where intro.starts(with: rest.suffix(n)) {
          pending = Array(rest.suffix(n))
          break
        }
        return found
      }
      let body = start + intro.count
      guard let (end, terminatorLength) = Self.terminator(in: text, from: body) else {
        if text.count - start <= maxPayload + intro.count { pending = Array(text[start...]) }
        return found
      }
      from = end + terminatorLength
      if end - body > maxPayload { continue }
      found.append(text[body..<end])
    }
  }

  /// Whether the chunk holds the introducer, or ends with the start of one, on its UTF-8 bytes (no copy for a native
  /// string).
  private func mayHold(_ chunk: String) -> Bool {
    var chunk = chunk
    return chunk.withUTF8 { bytes in
      var from = 0
      while let at = bytes[from...].firstIndex(of: 0x1B) {
        let rest = bytes[at...]
        if rest.count >= introBytes.count {
          if rest.prefix(introBytes.count).elementsEqual(introBytes) { return true }
        } else if introBytes.starts(with: rest) {
          return true
        }
        from = at + 1
      }
      return false
    }
  }

  private static func find(_ pattern: [UInt16], in text: [UInt16], from: Int) -> Int? {
    var i = from
    while i + pattern.count <= text.count {
      if text[i] == pattern[0] && text[i..<(i + pattern.count)].elementsEqual(pattern) { return i }
      i += 1
    }
    return nil
  }

  /// The earlier of BEL and ST (`ESC \`) from `from`, with its length.
  private static func terminator(in text: [UInt16], from: Int) -> (Int, Int)? {
    var i = from
    while i < text.count {
      if text[i] == bel { return (i, 1) }
      if text[i] == esc && i + 1 < text.count && text[i + 1] == backslash { return (i, 2) }
      i += 1
    }
    return nil
  }
}
