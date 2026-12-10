// TR_PORT (PRD F4 · 脚本与端口), the port of src/shared/ports.ts: every worktree gets its own block of ports, injected
// into each of its terminals as TR_PORT (the first port of the block), so dev servers in parallel worktrees never ask
// for the same one. Replayed against Vectors/repo-scripts.json (src/shared/repo-scripts.vectors.test.ts).

public enum PortBlocks {
  /// Each worktree gets this many ports: TR_PORT … TR_PORT + 9.
  public static let size = 10.0

  /// How many whole blocks fit between `base` and 65535.
  public static func count(base: Double) -> Int {
    Int(Swift.max(0, ((65536 - base) / size).rounded(.down)))
  }

  public static func port(base: Double, index: Double) -> Double { base + index * size }

  /// The block for `path`: the one it already has (if it still fits under `base`), else the lowest free one. Blocks of
  /// folders that no longer exist are given back first. Nil when every block is taken. Never two paths on one block.
  /// `assigned` maps folders to block indexes (numbers), in the store's order.
  public static func allocate(
    _ assigned: JSONObject, path: String, base: Double, exists: (String) -> Bool
  ) -> (assigned: JSONObject, index: Double)? {
    let count = count(base: base)
    if let own = assigned[path]?.number, own < Double(count) { return (assigned, own) }
    var kept = JSONObject()
    var taken = Set<Double>()
    for (other, value) in assigned.entries {
      guard let index = value.number else { continue }
      if other.jsEquals(path) || !exists(other) || taken.contains(index) { continue }
      kept[other] = .number(index)
      taken.insert(index)
    }
    for index in 0..<count where !taken.contains(Double(index)) {
      kept[path] = .number(Double(index))
      return (kept, Double(index))
    }
    return nil
  }
}
