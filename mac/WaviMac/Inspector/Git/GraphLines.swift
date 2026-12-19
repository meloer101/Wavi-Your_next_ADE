// How a commit row's lanes are drawn (Figma 163A, PRD v1.359): rows 26 high, lanes 12 apart from 8, lines 2 wide,
// nodes 8 (a merge's 6); a branch tip (nothing above leads into it) is a ring. Every line crosses a row boundary
// vertically in its own column; a line that joins another column turns there with a quarter arc of radius 6 and runs
// level at mid-row into the node (VS Code's graph), and a lane that slides one column left bends with two such arcs.
// Colours are opaque, so lines that meet do not darken where they overlap. GitLanes (WaviKit) decides the columns.
import SwiftUI
import WaviKit

enum GraphLines {
  static let rowHeight: CGFloat = 26
  static let mid = rowHeight / 2
  static let laneX0: CGFloat = 8
  static let laneGap: CGFloat = 12
  /// The arc a line turns with; at most half the lane gap, so a one-column slide is two arcs and nothing straight.
  static let turnRadius: CGFloat = 6
  /// From the last lane to the text.
  static let textGap: CGFloat = 12
  static let nodeRadius: CGFloat = 4
  static let mergeRadius: CGFloat = 3
  static let lineWidth: CGFloat = 2
  /// Columns drawn at most; anything further right is clipped.
  static let maxColumns = 16

  static func laneX(_ col: Int) -> CGFloat { laneX0 + CGFloat(col) * laneGap }

  /// Where the commit text starts for a graph `columns` wide.
  static func textLeft(_ columns: Int) -> CGFloat { laneX(max(1, min(columns, maxColumns)) - 1) + textGap }

  /// Lane colour 0 is the trunk (neutral grey); 1…5 cycle through system colours, blue first.
  static func color(_ index: Int) -> Color {
    index == 0 ? Color(nsColor: .systemGray) : palette[(index - 1) % palette.count]
  }

  private static let palette: [Color] = [.blue, .purple, .green, .orange, .teal]

  struct Segment: Hashable {
    enum Shape: Hashable {
      /// Straight from `from` to `to`.
      case straight
      /// Down `from`'s column, a quarter arc, then level into the node at `to`.
      case turnIn
      /// Level out of the node at `from`, a quarter arc, then down `to`'s column.
      case turnOut
      /// Down `from`'s column, two arcs across to `to`'s column at mid-row, then down it.
      case slide
    }

    var from: CGPoint
    var to: CGPoint
    var color: Int
    var shape: Shape = .straight
  }

  /// A branch tip: no line comes into the node from above.
  static func isTip(_ row: GraphRow) -> Bool { row.incoming.isEmpty }

  /// A merge: the node sends a line to each of two or more parents.
  static func isMerge(_ row: GraphRow) -> Bool { row.outgoing.count > 1 }

  /// The row's lines in row coordinates, all within 0…26.
  static func segments(_ row: GraphRow) -> [Segment] {
    let node = CGPoint(x: laneX(row.col), y: mid)
    let h = rowHeight
    var lines: [Segment] = []
    for through in row.through {
      let x0 = laneX(through.from)
      let x1 = laneX(through.to)
      lines.append(
        Segment(
          from: CGPoint(x: x0, y: 0), to: CGPoint(x: x1, y: h), color: through.color,
          shape: x0 == x1 ? .straight : .slide))
    }
    for incoming in row.incoming {
      let x = laneX(incoming.col)
      lines.append(
        Segment(
          from: CGPoint(x: x, y: 0), to: node, color: incoming.color,
          shape: incoming.col == row.col ? .straight : .turnIn
        ))
    }
    for outgoing in row.outgoing {
      let x = laneX(outgoing.col)
      lines.append(
        Segment(
          from: node, to: CGPoint(x: x, y: h), color: outgoing.color,
          shape: outgoing.col == row.col ? .straight : .turnOut))
    }
    // A ring leaves its middle empty: the line starts at its edge, on the side it leaves by.
    guard isTip(row) else { return lines }
    return lines.map { segment in
      var segment = segment
      if segment.from == node {
        segment.from =
          segment.shape == .turnOut
          ? CGPoint(x: node.x + (segment.to.x > node.x ? nodeRadius : -nodeRadius), y: node.y)
          : CGPoint(x: node.x, y: node.y + nodeRadius)
      }
      return segment
    }
  }

  /// The segment's outline: straight legs, each corner rounded with a quarter arc of `turnRadius`.
  static func path(_ segment: Segment) -> Path {
    let a = segment.from
    let b = segment.to
    let corners: [CGPoint]
    switch segment.shape {
    case .straight: corners = []
    case .turnIn: corners = [CGPoint(x: a.x, y: b.y)]
    case .turnOut: corners = [CGPoint(x: b.x, y: a.y)]
    case .slide: corners = [CGPoint(x: a.x, y: mid), CGPoint(x: b.x, y: mid)]
    }
    var path = Path()
    path.move(to: a)
    for (i, corner) in corners.enumerated() {
      path.addArc(tangent1End: corner, tangent2End: i + 1 < corners.count ? corners[i + 1] : b, radius: turnRadius)
    }
    path.addLine(to: b)
    return path
  }
}

/// One row's lanes and node.
struct GraphLanes: View {
  let row: GraphRow
  let width: CGFloat

  var body: some View {
    Canvas { context, _ in
      let style = StrokeStyle(lineWidth: GraphLines.lineWidth, lineCap: .round, lineJoin: .round)
      for segment in GraphLines.segments(row) {
        context.stroke(GraphLines.path(segment), with: .color(GraphLines.color(segment.color)), style: style)
      }
      let center = CGPoint(x: GraphLines.laneX(row.col), y: GraphLines.mid)
      let color = GraphLines.color(row.color)
      if GraphLines.isTip(row) {
        let r = GraphLines.nodeRadius - GraphLines.lineWidth / 2
        context.stroke(
          Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)), with: .color(color),
          lineWidth: GraphLines.lineWidth)
      } else {
        let r = GraphLines.isMerge(row) ? GraphLines.mergeRadius : GraphLines.nodeRadius
        context.fill(
          Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)), with: .color(color))
      }
    }
    .frame(width: width, height: GraphLines.rowHeight)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
