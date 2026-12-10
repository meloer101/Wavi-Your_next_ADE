// The TS shapes of the git parsers' results, for replaying git-log.json, git-lanes.json, worktree-files.json,
// git-merge.json and git-worktrees.json: each Swift value is written as the JSON the TS `JSON.stringify` gives
// (undefined fields left out, null kept), and the inputs are read back from it.
import Testing

@testable import WaviKit

private func int(_ n: Int) -> JSONValue { .number(Double(n)) }
private func int(_ n: Int?) -> JSONValue { n.map(int) ?? .null }
private func str(_ s: String?) -> JSONValue { s.map(JSONValue.string) ?? .null }
private func strings(_ list: [String]) -> JSONValue { .array(list.map(JSONValue.string)) }

extension JSONValue {
  /// A string array (`["a", "b"]`).
  var strings: [String]? { array?.map { $0.string ?? "" } }
}

extension GitCommit {
  var json: JSONValue {
    .object([
      "hash": .string(hash), "parents": strings(parents), "time": int(time), "author": .string(author),
      "subject": .string(subject),
    ])
  }
}

extension GitGraphRef {
  var json: JSONValue { .object(["name": .string(name), "kind": .string(kind.rawValue), "hash": .string(hash)]) }

  init(json: JSONValue) {
    self.init(
      name: json["name"]!.string!, kind: GitRefKind(rawValue: json["kind"]!.string!)!, hash: json["hash"]!.string!)
  }
}

extension GitWorktreeEntry {
  var json: JSONValue { .object(["path": .string(path), "head": str(head), "branch": str(branch)]) }
}

extension GitTrunk {
  var json: JSONValue { .object(["name": .string(name), "hash": .string(hash)]) }
}

extension GitFileChange {
  var json: JSONValue {
    .fields([
      ("path", .string(path)), ("oldPath", oldPath.map(JSONValue.string)), ("status", .string(status.rawValue)),
      ("added", int(added)), ("removed", int(removed)), ("untracked", untracked.map(JSONValue.bool)),
      ("nested", nested.map(JSONValue.bool)), ("tooLarge", tooLarge.map(JSONValue.bool)),
    ])
  }
}

extension GitAheadBehind {
  var json: JSONValue { .object(["ahead": int(ahead), "behind": int(behind)]) }
}

extension GitCommitDetail {
  var json: JSONValue {
    .object([
      "body": .string(body),
      "coAuthors": .array(coAuthors.map { .object(["name": .string($0.name), "email": .string($0.email)]) }),
      "parents": strings(parents),
      "files": .array(
        files.map {
          .object([
            "path": .string($0.path), "added": int($0.added), "removed": int($0.removed), "binary": .bool($0.binary),
          ])
        }),
      "fileCount": int(fileCount),
      "total": .object(["added": int(total.added), "removed": int(total.removed)]),
    ])
  }
}

extension GitUpstream {
  var json: JSONValue {
    .object(["name": .string(name), "ahead": int(ahead), "behind": int(behind), "gone": .bool(gone)])
  }
}

extension GraphCommitInput {
  init(json: JSONValue) { self.init(hash: json["hash"]!.string!, parents: json["parents"]!.strings!) }
}

extension LaneState {
  var json: JSONValue {
    .object([
      "lanes": .array(lanes.map { $0.map { .object(["hash": .string($0.hash), "color": int($0.color)]) } ?? .null }),
      "reserved": .bool(reserved), "nextColor": int(nextColor),
    ])
  }

  init(json: JSONValue) {
    self.init(
      lanes: json["lanes"]!.array!.map { lane in
        lane == .null ? nil : LaneState.Lane(hash: lane["hash"]!.string!, color: lane["color"]!.int!)
      },
      reserved: json["reserved"] == .bool(true), nextColor: json["nextColor"]!.int!)
  }
}

extension GraphRow {
  var json: JSONValue {
    func lines(_ list: [LaneLine]) -> JSONValue {
      .array(list.map { .object(["col": int($0.col), "color": int($0.color)]) })
    }
    return .object([
      "col": int(col), "color": int(color),
      "through": .array(through.map { .object(["from": int($0.from), "to": int($0.to), "color": int($0.color)]) }),
      "incoming": lines(incoming), "outgoing": lines(outgoing), "width": int(width),
    ])
  }
}

extension GitStatusSnapshot {
  var json: JSONValue {
    .object(["changes": .object(changes.mapValues { .string($0.rawValue) }), "ignored": strings(ignored)])
  }

  init(json: JSONValue) {
    self.init(
      changes: (json["changes"]?.object ?? [:]).mapValues { GitLetter(rawValue: $0.string!)! },
      ignored: json["ignored"]?.strings ?? [])
  }
}

extension LineMarkRange {
  var json: JSONValue { .object(["from": int(from), "to": int(to), "kind": .string(kind.rawValue)]) }
}

extension MergeRequest {
  var json: JSONValue {
    .fields([
      ("root", .string(root)), ("worktree", .string(worktree)), ("method", .string(method.rawValue)),
      ("head", .string(head)), ("baseHead", .string(baseHead)), ("push", .bool(push)),
      ("title", title.map(JSONValue.string)), ("message", message.map(JSONValue.string)),
      ("closes", closes.map { int($0) }),
    ])
  }
}

extension GitMerge.MergeTree {
  var json: JSONValue {
    .object([
      "tree": .string(tree),
      "conflicts": .array(conflicts.map { .object(["path": .string($0.path), "type": .string($0.type)]) }),
    ])
  }
}

extension PorcelainWorktree {
  var json: JSONValue {
    .object([
      "path": .string(path), "head": str(head), "branch": str(branch), "bare": .bool(bare), "locked": .bool(locked),
      "prunable": str(prunable),
    ])
  }
}

extension UnreachableLog {
  var json: JSONValue { .object(["commits": int(commits), "headIsSnapshot": .bool(headIsSnapshot)]) }
}

extension GitLineCounts {
  var json: JSONValue { .object(["added": int(added), "removed": int(removed)]) }
}
