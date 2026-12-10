// How a commit row's lanes are drawn (Figma 138H Graph): rows 26 high, lanes 14 apart from 12, lines 2 wide, nodes 8;
// a branch tip (nothing above leads into it) is a ring. Lines are straight: a line that joins another column runs
// down its own column to the middle of the row above and then straight into the node (Figma's lane shape), unless
// the line above is not straight, when it turns within the row. GitLanes (WaviKit) decides the columns.
import SwiftUI
import WaviKit

enum GraphLines {
  static let rowHeight: CGFloat = 26
  static let mid = rowHeight / 2
  static let laneX0: CGFloat = 12
  static let laneGap: CGFloat = 14
  /// From the last lane to the text.
  static let textGap: CGFloat = 12
  static let nodeRadius: CGFloat = 4
  static let lineWidth: CGFloat = 2
  /// Columns drawn at most; anything further right is clipped.
  static let maxColumns = 16

  static func laneX(_ col: Int) -> CGFloat { laneX0 + CGFloat(col) * laneGap }

  /// Where the commit text starts for a graph `columns` wide.
  static func textLeft(_ columns: Int) -> CGFloat { laneX(max(1, min(columns, maxColumns)) - 1) + textGap }

  /// Lane colour 0 is the trunk (neutral, Figma's secondary label); 1…5 cycle through system colours, blue first.
  static func color(_ index: Int) -> Color {
    index == 0 ? Color.primary.opacity(0.5) : palette[(index - 1) % palette.count]
  }

  private static let palette: [Color] = [.blue, .purple, .green, .orange, .teal]

  struct Segment: Hashable {
    var from: CGPoint
    var to: CGPoint
    var color: Int
  }

  /// A branch tip: no line comes into the node from above.
  static func isTip(_ row: GraphRow) -> Bool { row.incoming.isEmpty }

  /// The row's lines in row coordinates; a line may start half a row above (y < 0) or end half a row below (y > 26).
  static func segments(prev: GraphRow?, row: GraphRow, next: GraphRow?) -> [Segment] {
    let node = CGPoint(x: laneX(row.col), y: mid)
    let h = rowHeight
    var lines: [Segment] = []
    func line(_ a: CGPoint, _ b: CGPoint, _ color: Int) { lines.append(Segment(from: a, to: b, color: color)) }
    // A line at the bottom of `col` that the next row draws on into its node.
    func bendsBelow(_ col: Int) -> Bool {
      guard let next else { return false }
      return next.incoming.contains { $0.col == col && $0.col != next.col } && straightBottom(row, col)
    }
    // A line at the top of `col` that the row above already drew down to this row's middle.
    func bentAbove(_ col: Int) -> Bool {
      guard let prev else { return false }
      return prev.outgoing.contains { $0.col == col && $0.col != prev.col } && straightTop(row, col)
    }

    for through in row.through {
      let x0 = laneX(through.from)
      let x1 = laneX(through.to)
      if through.from != through.to {
        line(CGPoint(x: x0, y: 0), CGPoint(x: x1, y: h), through.color)
        continue
      }
      let top: CGFloat = bentAbove(through.from) ? mid : 0
      let bottom: CGFloat = bendsBelow(through.to) ? mid : h
      if top < bottom { line(CGPoint(x: x0, y: top), CGPoint(x: x0, y: bottom), through.color) }
    }
    for incoming in row.incoming {
      let x = laneX(incoming.col)
      if incoming.col == row.col {
        if !bentAbove(incoming.col) { line(CGPoint(x: x, y: 0), node, incoming.color) }
      } else if let prev, straightBottom(prev, incoming.col) {
        line(CGPoint(x: x, y: -mid), node, incoming.color)
      } else {
        line(CGPoint(x: x, y: 0), node, incoming.color)
      }
    }
    for outgoing in row.outgoing {
      let x = laneX(outgoing.col)
      if outgoing.col == row.col {
        if !bendsBelow(outgoing.col) { line(node, CGPoint(x: x, y: h), outgoing.color) }
      } else if let next, straightTop(next, outgoing.col) {
        line(node, CGPoint(x: x, y: h + mid), outgoing.color)
      } else {
        line(node, CGPoint(x: x, y: h), outgoing.color)
      }
    }
    // A ring leaves its middle empty.
    guard isTip(row) else { return lines }
    return lines.map { segment in
      var segment = segment
      if segment.from == node { segment.from = trimmed(node, toward: segment.to) }
      if segment.to == node { segment.to = trimmed(node, toward: segment.from) }
      return segment
    }
  }

  /// A straight vertical line ends at the bottom of `col`: a lane passing in that column, or the node's own line down.
  private static func straightBottom(_ row: GraphRow, _ col: Int) -> Bool {
    row.through.contains { $0.from == col && $0.to == col }
      || (row.col == col && row.outgoing.contains { $0.col == col })
  }

  /// A straight vertical line starts at the top of `col`: a lane passing in that column, or the line into the node.
  private static func straightTop(_ row: GraphRow, _ col: Int) -> Bool {
    row.through.contains { $0.from == col && $0.to == col }
      || (row.col == col && row.incoming.contains { $0.col == col })
  }

  private static func trimmed(_ node: CGPoint, toward other: CGPoint) -> CGPoint {
    let dx = other.x - node.x
    let dy = other.y - node.y
    let length = (dx * dx + dy * dy).squareRoot()
    guard length > nodeRadius else { return node }
    return CGPoint(x: node.x + dx / length * nodeRadius, y: node.y + dy / length * nodeRadius)
  }
}

/// One row's lanes and node, drawn half a row past the row on each side for the lines that cross into it.
struct GraphLanes: View {
  let prev: GraphRow?
  let row: GraphRow
  let next: GraphRow?
  let width: CGFloat

  var body: some View {
    Canvas { context, _ in
      context.translateBy(x: 0, y: GraphLines.mid)
      let style = StrokeStyle(lineWidth: GraphLines.lineWidth, lineCap: .round, lineJoin: .round)
      for segment in GraphLines.segments(prev: prev, row: row, next: next) {
        var path = Path()
        path.move(to: segment.from)
        path.addLine(to: segment.to)
        context.stroke(path, with: .color(GraphLines.color(segment.color)), style: style)
      }
      let center = CGPoint(x: GraphLines.laneX(row.col), y: GraphLines.mid)
      let color = GraphLines.color(row.color)
      if GraphLines.isTip(row) {
        let r = GraphLines.nodeRadius - GraphLines.lineWidth / 2
        context.stroke(
          Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)), with: .color(color),
          lineWidth: GraphLines.lineWidth)
      } else {
        let r = GraphLines.nodeRadius
        context.fill(
          Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)), with: .color(color))
      }
    }
    .frame(width: width, height: GraphLines.rowHeight + GraphLines.mid * 2)
    .offset(y: -GraphLines.mid)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
