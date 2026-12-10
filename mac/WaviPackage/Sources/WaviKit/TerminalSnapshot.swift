// A terminal's last screen, kept so a reopened session paints it at once instead of staying blank while
// `claude --resume` starts (src/main/terminal-snapshot-file.ts, terminal-snapshots.ts; PRD §6.21): what a snapshot
// file holds, which files count as one, and which session ids name a file. The files are WaviCore's
// `TerminalSnapshotFiles`.
import Foundation

public struct TerminalSnapshot: Hashable, Sendable {
  public var cols: Int
  public var rows: Int
  /// xterm SerializeAddon output (no modes).
  public var data: String

  public init(cols: Int, rows: Int, data: String) {
    self.cols = cols
    self.rows = rows
    self.data = data
  }
}

extension TerminalSnapshot {
  /// A few thousand rows of styled text; anything bigger (UTF-16 units) is dropped rather than slowing the next launch.
  public static let maxChars = 2 * 1024 * 1024
  /// Snapshots of sessions that were not opened for this long are deleted at startup.
  public static let maxAgeMs: Double = 30 * 24 * 60 * 60 * 1000
  /// The longest a quit waits for snapshot writes still in flight (terminal-snapshots.ts `QUIT_WAIT_MS`).
  public static let quitWaitMs = 2000
  /// pty/validate.ts `MAX_DIMENSION`.
  static let maxDimension = 1000

  /// `parseSessionId`: `/^[A-Za-z0-9._:-]{1,128}$/`. The pattern has no `/`, so the file name stays in the folder.
  public static func isValidSessionId(_ id: String) -> Bool {
    JSCheck.matches(id, all: JSCheck.alnum(or: "._:-"), min: 1, max: 128)
  }

  /// `parseSize` and the data limit of `parseSnapshot`.
  public var isValid: Bool {
    (1...Self.maxDimension).contains(cols) && (1...Self.maxDimension).contains(rows)
      && data.utf16.count <= Self.maxChars
  }

  /// `parseSnapshot` of a file's parsed JSON: nil for anything that is not a snapshot.
  public static func parse(_ value: OrderedJSON?) -> TerminalSnapshot? {
    guard let object = value?.object, let data = object["data"]?.string else { return nil }
    func dimension(_ v: OrderedJSON?) -> Int? {
      guard let n = v?.number, JSCheck.isInteger(n), n >= 1, n <= Double(maxDimension) else { return nil }
      return Int(n)
    }
    guard let cols = dimension(object["cols"]), let rows = dimension(object["rows"]) else { return nil }
    let snapshot = TerminalSnapshot(cols: cols, rows: rows, data: data)
    return snapshot.isValid ? snapshot : nil
  }

  /// The file's text: `JSON.stringify({ cols, rows, data })`.
  public var fileText: String {
    OrderedJSON.object(
      JSONObject([("cols", .number(Double(cols))), ("rows", .number(Double(rows))), ("data", .string(data))])
    ).stringify()
  }
}
