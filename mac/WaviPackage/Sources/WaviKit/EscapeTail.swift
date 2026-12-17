// Where a terminal output stream stands between chunks: in plain text, or inside an escape sequence a read cut in two.
// The pty daemon keeps one per session so that a client attaching between the two halves does not get the second half
// as text: its screen ends with the sequence's start (`cut`), which the live output then completes, or, for a string
// longer than `maxCut`, the daemon drops the rest of the sequence from the live output (`feed`'s `finish`). A VT500
// parser reduced to what tells a sequence's end (ECMA-48 / xterm ctlseqs): ESC, CSI, OSC (BEL or ST), DCS / SOS / PM /
// APC (ST), CAN and SUB. 8-bit C1 controls are text in a UTF-8 stream, as the mirror reads them. Pure.

public struct EscapeTail: Sendable, Equatable {
  /// The longest sequence start kept for replay, in UTF-8 bytes.
  public static let maxCut = 4096

  enum State: Sendable, Equatable {
    case ground
    /// After ESC.
    case escape
    /// ESC and intermediates (`ESC ( B`).
    case escapeIntermediate
    case csi
    /// OSC: ends at BEL or ST.
    case osc
    /// DCS, SOS, PM, APC: end at ST.
    case string
  }

  private static let esc: UInt8 = 0x1B
  private static let bel: UInt8 = 0x07
  private static let can: UInt8 = 0x18
  private static let sub: UInt8 = 0x1A
  private static let backslash: UInt8 = 0x5C

  private(set) var state = State.ground
  /// The open sequence's bytes so far, up to `maxCut`.
  private var kept: [UInt8] = []
  private var overflow = false

  public init() {}

  /// The stream stops inside an escape sequence.
  public var inSequence: Bool { state != .ground }

  /// The open sequence's start, for a client to replay so the next output completes it; nil in plain text or when the
  /// sequence is longer than `maxCut`.
  public var cut: String? {
    guard inSequence, !overflow else { return nil }
    return String(decoding: kept, as: UTF8.self)
  }

  /// Takes the next chunk. `finish`: how many UTF-16 units at its start belong to the sequence that was open before it
  /// (0 when none was); `closed`: that sequence ended in this chunk (always true when none was open).
  @discardableResult
  public mutating func feed(_ text: String) -> (finish: Int, closed: Bool) {
    var text = text
    return text.withUTF8 { bytes in
      var finish = (finish: 0, closed: true)
      if state != .ground {
        // Rare (a read cut a sequence): the byte offset is turned into UTF-16 units the slow way.
        let end = finishing(bytes)
        finish = (String(decoding: bytes[..<end.at], as: UTF8.self).utf16.count, end.closed)
      }
      // An ESC starts a new sequence whatever came before it (it ends a string as ST or aborts it), so only what
      // follows the last ESC says where the chunk leaves the stream; without one an open sequence goes on.
      if let last = bytes.lastIndex(of: Self.esc) {
        state = .ground
        kept.removeAll(keepingCapacity: true)
        overflow = false
        run(bytes[last...])
      } else if state != .ground {
        run(bytes[...])
      }
      return finish
    }
  }

  private mutating func run(_ bytes: Slice<UnsafeBufferPointer<UInt8>>) {
    for byte in bytes {
      state = Self.step(state, byte)
      if state == .ground {
        // No ESC follows (`feed` starts at the last one): the rest is text.
        kept.removeAll(keepingCapacity: true)
        overflow = false
        return
      }
      if kept.count < Self.maxCut { kept.append(byte) } else { overflow = true }
    }
  }

  /// Where the open sequence ends in this chunk: after its final byte, BEL, ST or CAN / SUB, or before an ESC that
  /// aborts it.
  private func finishing(_ bytes: UnsafeBufferPointer<UInt8>) -> (at: Int, closed: Bool) {
    var state = self.state
    var i = 0
    while i < bytes.count {
      let byte = bytes[i]
      if byte == Self.esc {
        let stringState = state == .osc || state == .string
        if stringState && i + 1 < bytes.count && bytes[i + 1] == Self.backslash { return (i + 2, true) }
        // An ESC that ends the chunk may still be the start of an ST.
        if stringState && i + 1 == bytes.count { return (bytes.count, false) }
        return (i, true)
      }
      state = Self.step(state, byte)
      if state == .ground { return (i + 1, true) }
      i += 1
    }
    return (bytes.count, false)
  }

  static func step(_ state: State, _ byte: UInt8) -> State {
    if byte == can || byte == sub { return .ground }
    if byte == esc { return .escape }
    switch state {
    case .ground:
      return .ground
    case .escape:
      switch byte {
      case UInt8(ascii: "["): return .csi
      case UInt8(ascii: "]"): return .osc
      case UInt8(ascii: "P"), UInt8(ascii: "X"), UInt8(ascii: "^"), UInt8(ascii: "_"): return .string
      case 0x20...0x2F: return .escapeIntermediate
      case 0x30...0x7E: return .ground
      // C0 controls inside a sequence are carried out and leave it open.
      case 0x00...0x1F: return .escape
      default: return .ground
      }
    case .escapeIntermediate:
      switch byte {
      case 0x20...0x2F, 0x00...0x1F: return .escapeIntermediate
      default: return .ground
      }
    case .csi:
      switch byte {
      case 0x20...0x3F, 0x00...0x1F: return .csi
      default: return .ground
      }
    case .osc:
      return byte == bel ? .ground : .osc
    case .string:
      return .string
    }
  }
}
