// OSC 7501 “Program Status” (spec rev 0.4, superlogical.com/rex/docs/build/program-status): a program tells its
// terminal what it is doing — `ESC ] 7501 ; key=value : key=value … ST|BEL`. Port of src/shared/program-status.ts
// (see there for which agents emit it); Tests/WaviKitTests/Vectors/program-status.json holds its outputs. Lengths are
// UTF-16 units as in the TS, except the message, which is cut at code points there too. Pure.

public enum ProgramState: String, Sendable {
  case idle, working, done, blocked, error, clear
}

public struct ProgramStatus: Equatable, Sendable {
  /// What `blocked` waits for.
  public enum Kind: String, Sendable {
    case permission, question, auth
  }

  public var state: ProgramState
  public var kind: Kind?
  /// A short human line (base64 on the wire), one line, at most `maxMessage` code points.
  public var message: String?

  public init(state: ProgramState, kind: Kind? = nil, message: String? = nil) {
    self.state = state
    self.kind = kind
    self.message = message
  }

  static let maxPayload = 4096
  static let maxMessage = 120

  /// The payload of a status query (`OSC 7501 ; ?`): the program asks whether the terminal understands the protocol.
  public static let query = "?"
  /// The terminal's answer to a query (spec: MUST reply `?`; without the lists the full sets are assumed).
  public static let reply = "\u{1B}]7501;?\u{1B}\\"

  /// Parses a status report; nil for the query, an unknown state or anything malformed.
  public static func parse(_ payload: String) -> ProgramStatus? {
    parse(units: ArraySlice(payload.utf16))
  }

  static func parse(units payload: ArraySlice<UInt16>) -> ProgramStatus? {
    guard !payload.isEmpty, payload.count <= maxPayload, payload.first != questionMark else { return nil }
    var fields: [String: String] = [:]
    for part in payload.split(separator: colon, omittingEmptySubsequences: false) {
      guard let eq = part.firstIndex(of: equals), eq > part.startIndex else { continue }
      let key = JSText.string(JSText.trim(part[..<eq])).lowercased()
      // A repeated key takes the last value.
      if key.utf16.count <= 16 { fields[key] = JSText.string(JSText.trim(part[(eq + 1)...])) }
    }
    // A child record (background task, subagent) is not the session's own state.
    guard fields["id"] == nil, let state = fields["state"].flatMap(ProgramState.init(rawValue:)) else {
      return nil
    }
    var status = ProgramStatus(state: state)
    status.kind = fields["kind"].flatMap(Kind.init(rawValue:))
    if let msg = fields["msg"], !msg.isEmpty, let decoded = decodeBase64UTF8(msg),
      // Decoded text with any control character is discarded (spec), not cleaned.
      !decoded.unicodeScalars.contains(where: isControl)
    {
      status.message = cleanMessage(decoded)
    }
    return status
  }

  private static let questionMark = UInt16(UInt8(ascii: "?"))
  private static let colon = UInt16(UInt8(ascii: ":"))
  private static let equals = UInt16(UInt8(ascii: "="))

  private static func isControl(_ s: Unicode.Scalar) -> Bool {
    s.value <= 0x1F || (0x7F...0x9F).contains(s.value)
  }

  private static func isBidiControl(_ s: Unicode.Scalar) -> Bool {
    switch s.value {
    case 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: true
    default: false
    }
  }

  /// One line, no control characters, at most `maxMessage` code points; nil when nothing is left.
  static func cleanMessage(_ raw: String) -> String? {
    var spaced = String.UnicodeScalarView()
    for s in raw.unicodeScalars { spaced.append(isControl(s) || isBidiControl(s) ? " " : s) }
    let line = JSText.string(JSText.collapseWhitespace(String(spaced).utf16))
    guard !line.isEmpty else { return nil }
    let scalars = line.unicodeScalars
    guard scalars.count > maxMessage else { return line }
    return String(String.UnicodeScalarView(scalars.prefix(maxMessage))) + "…"
  }

  /// `atob` (forgiving base64, base64url letters accepted first) then strict UTF-8 with the leading BOM dropped, as
  /// `new TextDecoder('utf-8', { fatal: true })` does.
  static func decodeBase64UTF8(_ value: String) -> String? {
    var letters = Array(value.utf8)
    // The TS's /^[A-Za-z0-9+/_-]*={0,2}$/.
    let body = letters.prefix(while: { $0 != UInt8(ascii: "=") })
    guard letters.count - body.count <= 2, letters[body.count...].allSatisfy({ $0 == UInt8(ascii: "=") })
    else { return nil }
    if letters.count % 4 == 0 { letters = Array(body) }
    guard letters.count % 4 != 1 else { return nil }
    var bytes: [UInt8] = []
    var buffer: UInt32 = 0
    var bits = 0
    for letter in letters {
      guard let sextet = sextet(letter) else { return nil }
      buffer = buffer << 6 | sextet
      bits += 6
      if bits >= 8 {
        bits -= 8
        bytes.append(UInt8(truncatingIfNeeded: buffer >> UInt32(bits)))
      }
    }
    if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
    return String(validating: bytes, as: UTF8.self)
  }

  private static func sextet(_ letter: UInt8) -> UInt32? {
    switch letter {
    case UInt8(ascii: "A")...UInt8(ascii: "Z"): UInt32(letter - UInt8(ascii: "A"))
    case UInt8(ascii: "a")...UInt8(ascii: "z"): UInt32(letter - UInt8(ascii: "a") + 26)
    case UInt8(ascii: "0")...UInt8(ascii: "9"): UInt32(letter - UInt8(ascii: "0") + 52)
    case UInt8(ascii: "+"), UInt8(ascii: "-"): 62
    case UInt8(ascii: "/"), UInt8(ascii: "_"): 63
    default: nil
    }
  }
}

public enum ProgramStatusEvent: Equatable, Sendable {
  case query
  case report(ProgramStatus)
}

/// Finds OSC 7501 sequences in a PTY output stream that arrives in chunks (a sequence may span chunks). Everything
/// else passes by untouched; this only watches. A sequence longer than the spec's 4096 bytes is dropped whole.
public struct ProgramStatusScanner: Sendable {
  private var osc = OscScanner(code: 7501, maxPayload: ProgramStatus.maxPayload)

  public init() {}

  /// The queries and the reports (parsed root records) found in this chunk, in order.
  public mutating func feed(_ chunk: String) -> [ProgramStatusEvent] {
    osc.feed(chunk).compactMap { payload in
      if payload.first == UInt16(UInt8(ascii: "?")) { return .query }
      return ProgramStatus.parse(units: payload).map(ProgramStatusEvent.report)
    }
  }
}
