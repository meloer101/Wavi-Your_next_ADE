// The PTY ids of the right panel's 终端 shells (PRD F17), the port of src/shared/panel-terminal.ts:
// `panel-<worktreeId>-<n>`, so they never collide with a session's id and the shells the pty daemon still runs after a
// relaunch are found again by their worktree. Replayed against Vectors/panel-terminal.json
// (src/shared/panel-terminal.vectors.test.ts).

public enum PanelTerminalId {
  public struct Ref: Hashable, Sendable {
    public var worktreeId: String
    public var n: Int

    public init(worktreeId: String, n: Int) {
      self.worktreeId = worktreeId
      self.n = n
    }
  }

  private static let prefix = Array("panel-".utf16)
  /// `Number.MAX_SAFE_INTEGER`: a larger number is not a panel id (`Number.isSafeInteger`).
  private static let maxSafe = 9_007_199_254_740_991

  /// The PTY id of the worktree's `n`th panel shell (`panelTerminalId`).
  public static func make(_ worktreeId: String, _ n: Int) -> String { "panel-\(worktreeId)-\(n)" }

  /// The worktree and number of a panel shell's id; nil for any other id (a workspace session's). As the TS's
  /// `^panel-(.+)-([1-9]\d*)$` on UTF-16 units: the worktree id may itself contain dashes (the number is the part after
  /// the last one) but no line terminator (`.`).
  public static func parse(_ id: String) -> Ref? {
    let units = Array(id.utf16)
    guard units.count > prefix.count, Array(units[..<prefix.count]) == prefix,
      let dash = units.lastIndex(of: 0x2D), dash > prefix.count
    else { return nil }
    let worktree = units[prefix.count..<dash]
    let digits = units[(dash + 1)...]
    guard let first = digits.first, (0x31...0x39).contains(first), digits.allSatisfy({ (0x30...0x39).contains($0) }),
      !worktree.contains(where: { [0x0A, 0x0D, 0x2028, 0x2029].contains($0) })
    else { return nil }
    // More than 16 digits is past 2^53 either way; fewer fit an Int.
    guard digits.count <= 16, let n = Int(String(decoding: digits, as: UTF16.self)), n <= maxSafe else { return nil }
    return Ref(worktreeId: String(decoding: worktree, as: UTF16.self), n: n)
  }

  public static func isPanel(_ id: String) -> Bool { parse(id) != nil }

  /// The worktree's panel shells among `ids`, in the order they were opened (by number; equal numbers keep their order)
  /// (`panelTerminalsOf`).
  public static func of(_ ids: some Sequence<String>, worktreeId: String) -> [String] {
    ids.enumerated()
      .compactMap { at, id in parse(id).flatMap { $0.worktreeId.jsEquals(worktreeId) ? (at, $0.n, id) : nil } }
      .sorted { ($0.1, $0.0) < ($1.1, $1.0) }
      .map(\.2)
  }

  /// The number for the worktree's next shell: one past the highest among `ids` (1 when it has none)
  /// (`nextPanelTerminalNumber`).
  public static func nextNumber(_ ids: some Sequence<String>, worktreeId: String) -> Int {
    var high = 0
    for id in ids {
      if let ref = parse(id), ref.worktreeId.jsEquals(worktreeId), ref.n > high { high = ref.n }
    }
    return high + 1
  }
}
