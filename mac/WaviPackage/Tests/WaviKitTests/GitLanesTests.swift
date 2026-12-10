// Replays Vectors/git-lanes.json (src/shared/git-lanes.vectors.test.ts).
import Testing

@testable import WaviKit

@Suite struct GitLanesTests {
  static let file = "git-lanes"
  static let initialStates = VectorCase.list(file, "initialLaneState") { v, i in
    "trunk \(i): \(v["trunk"]?.string ?? "null")"
  }
  static let layouts = VectorCase.list(file, "layoutRows") { v, _ in v["name"]?.string ?? "" }

  @Test func laneColors() {
    #expect(GitLanes.laneColors == Vectors.load(Self.file, as: JSONValue.self)["LANE_COLORS"]!.int)
  }

  @Test(arguments: initialStates) func initialLaneState(_ c: VectorCase) {
    #expect(GitLanes.initialLaneState(trunk: c.value["trunk"]?.string).json == c.value["out"]!)
  }

  @Test(arguments: layouts) func layoutRows(_ c: VectorCase) {
    let commits = c.value["commits"]!.array!.map(GraphCommitInput.init(json:))
    let out = GitLanes.layoutRows(commits, state: LaneState(json: c.value["state"]!))
    #expect(.array(out.rows.map(\.json)) == c.value["out"]!["rows"]!)
    #expect(out.state.json == c.value["out"]!["state"]!)
  }
}
