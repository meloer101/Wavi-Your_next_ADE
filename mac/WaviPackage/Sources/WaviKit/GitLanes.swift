// Lane layout for the commit graph (PRD F6 / F17 Git · 图谱). Port of src/shared/git-graph/lanes.ts;
// Tests/WaviKitTests/Vectors/git-lanes.json holds its outputs. Pure and incremental: feed it `git log --topo-order`
// pages one after another with the state the previous page returned. O(commits · lanes).
//
// A lane is a column that "expects" a commit: the line drawn in it runs down until that commit's row. A line arriving
// from another column turns into the node at mid-row (a branch forking off); a line leaving for another column turns
// down from mid-row (a merge). Lanes are compacted at the bottom of every row, so when a branch ends the lanes to its
// right slide one column left within that row and the graph stays as narrow as the history allows. Each lane keeps
// the colour it was created with while it moves. Column 0 can be reserved for the trunk (the default branch's
// first-parent chain) before its tip shows up, so `main` stays the left-most line however many branches are newer;
// the trunk's colour is 0 and new lanes cycle through 1…laneColors.

public struct GraphCommitInput: Hashable, Sendable {
  public var hash: String
  /// First parent first, as git prints them. Parents outside the log (shallow clones) are simply never reached.
  public var parents: [String]

  public init(hash: String, parents: [String]) {
    self.hash = hash
    self.parents = parents
  }
}

public struct LaneLine: Hashable, Sendable {
  /// Column at the row's top (through, incoming) or bottom (outgoing).
  public var col: Int
  /// 0 = trunk, 1…laneColors.
  public var color: Int
}

public struct ThroughLine: Hashable, Sendable {
  /// Column at the top of the row and at the bottom (different when the lane slides left).
  public var from: Int
  public var to: Int
  public var color: Int
}

public struct GraphRow: Hashable, Sendable {
  /// Column of this commit's node (in the row's top coordinates).
  public var col: Int
  public var color: Int
  /// Lines that pass the row without touching the node.
  public var through: [ThroughLine]
  /// Lines from above that end at this node (includes `col` when the line comes straight down).
  public var incoming: [LaneLine]
  /// Lines the node sends down, one per parent in order, by their column at the row's bottom.
  public var outgoing: [LaneLine]
  /// Columns this row draws in (highest column used + 1).
  public var width: Int
}

public struct LaneState: Hashable, Sendable {
  public struct Lane: Hashable, Sendable {
    public var hash: String
    public var color: Int

    public init(hash: String, color: Int) {
      self.hash = hash
      self.color = color
    }
  }

  /// Per column: the commit the line in it runs toward. Compacted: only a row being laid out has gaps.
  public var lanes: [Lane?]
  /// Column 0 is held for the trunk tip but nothing is drawn in it until the tip's row.
  public var reserved: Bool
  /// Colour the next new lane gets (1…laneColors).
  public var nextColor: Int

  public init(lanes: [Lane?], reserved: Bool, nextColor: Int) {
    self.lanes = lanes
    self.reserved = reserved
    self.nextColor = nextColor
  }
}

public enum GitLanes {
  /// Colours other than the trunk's (lane/1…5).
  public static let laneColors = 5

  /// Starting state; `trunk` (the default branch tip) gets column 0.
  public static func initialLaneState(trunk: String? = nil) -> LaneState {
    if let trunk, !trunk.isEmpty {
      return LaneState(lanes: [LaneState.Lane(hash: trunk, color: 0)], reserved: true, nextColor: 1)
    }
    return LaneState(lanes: [], reserved: false, nextColor: 1)
  }

  /// Lays out the next commits; returns their rows and the state to continue with.
  public static func layoutRows(_ commits: [GraphCommitInput], state: LaneState) -> (rows: [GraphRow], state: LaneState)
  {
    var lanes = state.lanes
    var reserved = state.reserved
    var nextColor = state.nextColor
    func newColor() -> Int {
      let color = nextColor
      nextColor = (nextColor % laneColors) + 1
      return color
    }
    var rows: [GraphRow] = []

    for commit in commits {
      var incoming: [LaneLine] = []
      for (i, lane) in lanes.enumerated() where lane?.hash == commit.hash {
        incoming.append(LaneLine(col: i, color: lane!.color))
      }

      let col: Int
      let color: Int
      if let first = incoming.first {
        col = first.col
        color = first.color
      } else {
        // A branch tip nothing above points at: a new lane on the right.
        col = lanes.count
        color = newColor()
        lanes.append(LaneState.Lane(hash: commit.hash, color: color))
      }
      // The trunk tip's line starts here: there is nothing above it to come in.
      if reserved && col == 0 {
        reserved = false
        if !incoming.isEmpty { incoming.removeFirst() }
      }

      var throughFrom: [Int] = []
      for (i, lane) in lanes.enumerated() {
        if let lane, lane.hash != commit.hash, !(reserved && i == 0) { throughFrom.append(i) }
      }
      for line in incoming { lanes[line.col] = nil }
      lanes[col] = nil

      // Parents, by their column before compaction.
      var parentCols: [Int] = []
      for (index, parent) in commit.parents.enumerated() {
        if index == 0 {
          // The first parent keeps the node's lane and colour, even when another lane already waits for it: both run
          // down and the other one turns into the parent's node there (the usual fork shape).
          lanes[col] = LaneState.Lane(hash: parent, color: color)
          parentCols.append(col)
          continue
        }
        if let existing = lanes.firstIndex(where: { $0?.hash == parent }) {
          // Merging the trunk tip in from above it: the trunk's line now starts here.
          if existing == 0 { reserved = false }
          parentCols.append(existing)
          continue
        }
        let at = lanes.firstIndex(where: { $0 == nil }) ?? lanes.count
        let lane = LaneState.Lane(hash: parent, color: newColor())
        if at == lanes.count { lanes.append(lane) } else { lanes[at] = lane }
        parentCols.append(at)
      }

      // Compact: every surviving lane moves to its rank among the survivors.
      var bottom: [Int: Int] = [:]
      var next = 0
      for (i, lane) in lanes.enumerated() where lane != nil {
        bottom[i] = next
        next += 1
      }
      let through = throughFrom.map { ThroughLine(from: $0, to: bottom[$0]!, color: lanes[$0]!.color) }
      let outgoing = parentCols.map { LaneLine(col: bottom[$0]!, color: lanes[$0]!.color) }
      lanes = lanes.filter { $0 != nil }

      let widest = ([col] + through.map { max($0.from, $0.to) } + incoming.map(\.col) + outgoing.map(\.col)).max()!
      rows.append(
        GraphRow(col: col, color: color, through: through, incoming: incoming, outgoing: outgoing, width: widest + 1))
    }

    return (rows, LaneState(lanes: lanes, reserved: reserved, nextColor: nextColor))
  }
}
