// A session's terminal on the phone (PRD F22; design docs/prd/2026-12-22-design-phone-terminal.md; remote.ts
// `RemoteTerminal`): its rows as pieces of text in one style, and the keys of the phone's key row as the bytes a
// terminal sends. Pure; the window reads the screen (RemoteWindowSide), RemoteTerminals (WaviCore) keeps and pushes it.
import Foundation

/// A key of the phone's key row (Figma T2).
public enum TerminalKey: Hashable, Sendable {
  case esc, tab, shiftTab, up, down, left, right, enter
  /// With a lower-case letter.
  case ctrl(Character)

  private static let named: [(String, TerminalKey)] = [
    ("esc", .esc), ("tab", .tab), ("shift-tab", .shiftTab), ("up", .up), ("down", .down), ("left", .left),
    ("right", .right), ("enter", .enter),
  ]

  public init?(name: String) {
    if let key = Self.named.first(where: { $0.0 == name })?.1 {
      self = key
      return
    }
    guard name.hasPrefix("ctrl-"), name.count == 6, let letter = name.last, letter.isASCII, ("a"..."z").contains(letter)
    else {
      return nil
    }
    self = .ctrl(letter)
  }

  public var name: String {
    if case .ctrl(let letter) = self { return "ctrl-\(letter)" }
    return Self.named.first { $0.1 == self }!.0
  }

  /// What the terminal sends its program. `application`: the program asked for application cursor keys (DECCKM).
  public func bytes(application: Bool) -> String {
    let arrow = application ? "\u{1b}O" : "\u{1b}["
    switch self {
    case .esc: return "\u{1b}"
    case .tab: return "\t"
    case .shiftTab: return "\u{1b}[Z"
    case .up: return arrow + "A"
    case .down: return arrow + "B"
    case .right: return arrow + "C"
    case .left: return arrow + "D"
    case .enter: return "\r"
    case .ctrl(let letter): return String(UnicodeScalar(letter.asciiValue! & 0x1f))
    }
  }
}

/// What the window reads of a terminal at once: its screen, and the lines that left it since the last time.
public struct RemoteTerminal: Hashable, Sendable {
  public enum Color: Hashable, Sendable {
    case ansi(UInt8)
    case rgb(UInt8, UInt8, UInt8)

    var json: OrderedJSON {
      switch self {
      case .ansi(let code): .number(Double(code))
      case .rgb(let r, let g, let b): .string("#" + [r, g, b].map { String(format: "%02x", $0) }.joined())
      }
    }
  }

  public struct Style: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let bold = Style(rawValue: 1)
    public static let dim = Style(rawValue: 2)
    public static let italic = Style(rawValue: 4)
    public static let underline = Style(rawValue: 8)
    public static let inverse = Style(rawValue: 16)
    public static let struck = Style(rawValue: 32)
    /// Every character covers two cells.
    public static let wide = Style(rawValue: 64)
  }

  /// A piece of a row in one style; the default colours when nil.
  public struct Run: Hashable, Sendable {
    public var text: String
    public var foreground: Color?
    public var background: Color?
    public var style: Style

    public init(_ text: String, foreground: Color? = nil, background: Color? = nil, style: Style = []) {
      self.text = text
      self.foreground = foreground
      self.background = background
      self.style = style
    }

    var json: OrderedJSON {
      .fields([
        ("t", .string(text)), ("f", foreground?.json), ("b", background?.json),
        ("s", style.isEmpty ? nil : .number(Double(style.rawValue))),
      ])
    }
  }

  public struct Cursor: Hashable, Sendable {
    public var at: Int
    public var col: Int

    public init(at: Int, col: Int) {
      self.at = at
      self.col = col
    }
  }

  /// The lines a phone is given of a terminal, its screen included.
  public static let kept = 500

  /// The number of the first of `rows`, counted from the first line the terminal ever had.
  public var start: Int
  public var rows: [[Run]]
  public var cols: Int
  /// Nil while the program hides it.
  public var cursor: Cursor?
  /// A full-screen program: it scrolls its own view.
  public var full: Bool
  /// The rows read before are no longer what the terminal has (another size, another screen).
  public var reset: Bool

  public init(start: Int, rows: [[Run]], cols: Int, cursor: Cursor? = nil, full: Bool = false, reset: Bool = false) {
    self.start = start
    self.rows = rows
    self.cols = cols
    self.cursor = cursor
    self.full = full
    self.reset = reset
  }

  /// A size a phone's screen can have (`isTerminalSize`).
  static func size(_ raw: OrderedJSON?) -> Int? { whole(raw).flatMap { (10...500).contains($0) ? $0 : nil } }

  static func whole(_ raw: OrderedJSON?) -> Int? { raw?.number.flatMap(Int.init(exactly:)) }

  /// The event that brings a phone to the rows `start ..< end`, `changed` being those it does not have.
  public static func event(
    _ session: String, start: Int, end: Int, changed: [(at: Int, runs: [Run])], cols: Int, cursor: Cursor?,
    full: Bool, reset: Bool
  ) -> OrderedJSON {
    let rows = changed.map { row in
      OrderedJSON.fields([("at", .number(Double(row.at))), ("runs", .array(row.runs.map(\.json)))])
    }
    let data = OrderedJSON.fields([
      ("session", .string(session)), ("start", .number(Double(start))), ("end", .number(Double(end))),
      ("cols", .number(Double(cols))), ("reset", reset ? .bool(true) : nil), ("rows", .array(rows)),
      ("cursor", cursor.map { .fields([("at", .number(Double($0.at))), ("col", .number(Double($0.col)))]) }),
      ("full", full ? .bool(true) : nil),
    ])
    return .fields([("event", .string("terminal")), ("data", data)])
  }
}
