// Replays Vectors/conflict-radar.json (src/shared/conflict-radar.vectors.test.ts): the watch list's validation, cache
// keys, the merge plan, base tracking, and the mark in both languages. The checks with git are GitScenarioTests'.
import Testing

@testable import WaviKit

private func int(_ n: Int) -> JSONValue { .number(Double(n)) }

extension MergeConflict {
  var json: JSONValue { .object(["path": .string(path), "type": .string(type)]) }
  init(json: JSONValue) { self.init(path: json["path"]!.string!, type: json["type"]!.string!) }
}

private func conflicts(_ list: [MergeConflict]) -> JSONValue { .array(list.map(\.json)) }
private func conflicts(_ json: JSONValue) -> [MergeConflict] { json.array!.map(MergeConflict.init(json:)) }

extension RadarTarget {
  var json: JSONValue { .object(["root": .string(root), "worktree": .string(worktree), "stamp": .number(stamp)]) }
}

extension RadarWorktree {
  var json: JSONValue {
    .object([
      "worktree": .string(worktree), "branch": .string(branch), "base": .string(base), "behind": int(behind),
      "uncommitted": .bool(uncommitted), "baseConflicts": conflicts(baseConflicts), "baseMoved": .bool(baseMoved),
    ])
  }

  init(json: JSONValue) {
    self.init(
      worktree: json["worktree"]!.string!, branch: json["branch"]!.string!, base: json["base"]!.string!,
      behind: json["behind"]!.int!, uncommitted: json["uncommitted"]!.bool!,
      baseConflicts: conflicts(json["baseConflicts"]!), baseMoved: json["baseMoved"]!.bool!)
  }
}

extension RadarReport {
  init(json: JSONValue) {
    self.init(
      root: json["root"]!.string!, state: State(rawValue: json["state"]!.string!)!,
      worktrees: json["worktrees"]!.array!.map(RadarWorktree.init(json:)),
      pairs: json["pairs"]!.array!.map {
        RadarPair(a: $0["a"]!.string!, b: $0["b"]!.string!, conflicts: conflicts($0["conflicts"]!))
      })
  }
}

extension RadarJob {
  var json: JSONValue {
    switch self {
    case .pair(let a, let b, let key):
      .object(["kind": .string("pair"), "a": .string(a), "b": .string(b), "key": .string(key)])
    case .base(let worktree, let key):
      .object(["kind": .string("base"), "worktree": .string(worktree), "key": .string(key)])
    }
  }
}

extension RadarMark {
  var json: JSONValue {
    .object([
      "tone": .string(tone.rawValue), "label": .string(label), "detail": .string(detail),
      "pairs": .array(
        pairs.map {
          .object(["worktree": .string($0.worktree), "name": .string($0.name), "conflicts": conflicts($0.conflicts)])
        }),
      "self": selfWorktree.json,
    ])
  }
}

@Suite struct ConflictRadarTests {
  static let file = "conflict-radar"
  static let vectors = Vectors.load(file, as: JSONValue.self).expandingRuns
  static func numbered(_ section: String) -> [VectorCase] {
    VectorCase.list(file, section) { _, i in "\(section) \(i)" }
  }

  @Test(arguments: numbered("parseTargets")) func parseTargets(_ c: VectorCase) {
    let out = ConflictRadarRules.parseTargets(c.value["raw"]!).map { JSONValue.array($0.map(\.json)) } ?? .null
    #expect(out == c.value["out"]!)
  }

  @Test(arguments: numbered("parseTargetsCount")) func parseTargetsCount(_ c: VectorCase) {
    let raw = JSONValue.array(Array(repeating: c.value["item"]!, count: c.value["count"]!.int!))
    #expect(ConflictRadarRules.parseTargets(raw).map { int($0.count) } ?? .null == c.value["out"]!)
  }

  @Test(arguments: numbered("pairKey")) func pairKey(_ c: VectorCase) {
    #expect(ConflictRadarRules.pairKey(c.value["x"]!.string!, c.value["y"]!.string!) == c.value["out"]!.string!)
  }

  @Test(arguments: numbered("plan")) func plan(_ c: VectorCase) {
    let nodes = c.value["nodes"]!.array!.map {
      RadarNode(worktree: $0["worktree"]!.string!, commit: $0["commit"]!.string!, baseHead: $0["baseHead"]!.string!)
    }
    let cached = c.value["cached"]!.strings!
    let (jobs, missing) = ConflictRadarRules.plan(nodes, cached: cached.contains)
    #expect(.array(jobs.map(\.json)) == c.value["out"]!["jobs"]!)
    #expect(.array(missing.map(\.json)) == c.value["out"]!["missing"]!)
  }

  @Test(arguments: numbered("trackBase")) func trackBase(_ c: VectorCase) {
    var previous: BaseTrack?
    for (step, want) in zip(c.value["steps"]!.array!, c.value["out"]!.array!) {
      let next = ConflictRadarRules.trackBase(
        previous, baseHead: step["baseHead"]!.string!, behind: step["behind"]!.int!)
      #expect(JSONValue.object(["level": .string(next.level), "moved": .bool(next.moved)]) == want)
      previous = next
    }
  }

  @Test(arguments: numbered("mark")) func mark(_ c: VectorCase) {
    let report = RadarReport(json: Self.vectors["reports"]!.array![c.value["report"]!.int!])
    let names = Self.vectors["names"]!.object!
    for (lang, key) in [(Lang.zh, "zh"), (.en, "en")] {
      let mark = ConflictRadarRules.mark(
        report, worktree: c.value["worktree"]!.string!, nameOf: { names[$0]?.string ?? $0 }, lang: lang)
      #expect(mark?.json ?? .null == c.value["out"]![key]!, "\(key)")
    }
  }

  @Test func markWithoutReport() {
    #expect(ConflictRadarRules.mark(nil, worktree: "/a", nameOf: { $0 }, lang: .zh) == nil)
    #expect(Self.vectors["markWithoutReport"] == .object(["zh": .null, "en": .null]))
  }

  @Test func wantsRebase() {
    let report = RadarReport(json: Self.vectors["reports"]!.array![0])
    for want in Self.vectors["wantsRebase"]!.array! {
      let me = report.worktrees.first { $0.worktree == want["worktree"]!.string! }!
      #expect(ConflictRadarRules.wantsRebase(me) == want["out"]!.bool!, "\(me.worktree)")
    }
  }
}
