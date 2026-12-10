// 设置 · 智能体's version column and its 状态 准确 / 估计 (Figma 139A): `versionFromOutput` of src/main/agents-installed.ts
// and the pure half of src/renderer/settings/agents-model.ts (PRD §6.21). The words are the app's: this answers which
// one. Replayed against Vectors/agent-versions.json and Vectors/agents-model.json.

public enum AgentVersions {
  private static let token = JSRegex(#"\bv?(\d+\.\d+(?:\.\d+)?(?:[-+][0-9A-Za-z.-]+)?)\b"#)
  private static let leading = JSRegex(#"^(\d+(?:\.\d+)*)"#)

  /// The first version-looking token of a `--version` output (`codex-cli 0.164.0` → `0.164.0`), or nil.
  public static func fromOutput(_ output: String) -> String? {
    token.exec(output).flatMap { $0[1] }
  }

  /// `1.2.3` → [1, 2, 3]; anything after the numbers is ignored. Nil when it does not start with a number.
  public static func parts(_ version: String) -> [Double]? {
    guard let match = leading.exec(version)?[1] else { return nil }
    // `Number('0012')`: the digits as a double (a run too long for one is infinity, as in JavaScript).
    return match.split(separator: ".", omittingEmptySubsequences: false).map { Double($0) ?? .infinity }
  }

  /// a < b for dotted versions (missing parts count as 0).
  public static func below(_ a: String, _ b: String) -> Bool {
    guard let x = parts(a), let y = parts(b) else { return false }
    for i in 0..<max(x.count, y.count) {
      let d = (i < x.count ? x[i] : 0) - (i < y.count ? y[i] : 0)
      // Infinity − infinity is NaN, which JavaScript's `d !== 0` counts as a difference and `d < 0` as not below.
      if d != 0 || d.isNaN { return d < 0 }
    }
    return false
  }

  /// Too old for the precise path: it then runs with title-only status.
  public static func belowStatusVersion(_ agent: CliAgent, _ version: String?) -> Bool {
    guard let min = agent.spec.minStatusVersion, let version else { return false }
    return below(version, min)
  }

  public enum Accuracy: String, Hashable, Sendable {
    /// Wavi knows turns and dialogs (hooks or OSC 7501).
    case precise
    /// Only titles tell.
    case estimated
  }

  public static func accuracy(_ agent: CliAgent, _ version: String?) -> Accuracy {
    agent.spec.status != .title && !belowStatusVersion(agent, version) ? .precise : .estimated
  }

  /// The version to update to, when the row says so (升级到 … 以上才有准确状态); nil otherwise.
  public static func upgradeFor(_ agent: CliAgent, _ version: String?) -> String? {
    guard let min = agent.spec.minStatusVersion, !min.isEmpty, belowStatusVersion(agent, version) else { return nil }
    return min
  }
}
