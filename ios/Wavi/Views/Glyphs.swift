// Small marks used everywhere: the status glyph (the desktop's StatusGlyph v3, Figma 627:27332 — each state its own
// shape, never colour alone), the agent's mark (Figma 34K) and +/− counts.
import SwiftUI

/// 14×14: a turning arc (running), the halo dot (needs you), a check, a warning triangle, a ring, a dash.
struct StatusGlyph: View {
  let status: SessionStatus
  @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

  var body: some View {
    Group {
      switch status {
      // Scaled once, by this glyph: the spinner inside keeps its base size.
      case .running: Spinner().dynamicTypeSize(.large)
      case .needsYou:
        ZStack {
          Circle().fill(Color.statusAttentionBg)
          Circle().fill(Color.statusAttention).frame(width: 8, height: 8)
        }
      case .doneUnread:
        Path { p in
          p.move(to: CGPoint(x: 3.2, y: 7.3))
          p.addLine(to: CGPoint(x: 5.9, y: 10))
          p.addLine(to: CGPoint(x: 10.8, y: 4.4))
        }
        .stroke(Color.statusDone, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
      case .error:
        ZStack {
          Path { p in
            p.move(to: CGPoint(x: 7, y: 2.1))
            p.addLine(to: CGPoint(x: 12.3, y: 11.4))
            p.addLine(to: CGPoint(x: 1.7, y: 11.4))
            p.closeSubpath()
            p.move(to: CGPoint(x: 7, y: 5.6))
            p.addLine(to: CGPoint(x: 7, y: 8))
          }
          .stroke(Color.statusError, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
          Circle().fill(Color.statusError).frame(width: 1.4, height: 1.4).position(x: 7, y: 9.75)
        }
      case .idle: Circle().stroke(Color.statusIdle, lineWidth: 1.5).frame(width: 6.5, height: 6.5)
      case .exited:
        Path { p in
          p.move(to: CGPoint(x: 4.25, y: 7))
          p.addLine(to: CGPoint(x: 9.75, y: 7))
        }
        .stroke(Color.textHint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
      }
    }
    .frame(width: 14, height: 14)
    .glyphScale(scale)
    .accessibilityLabel(status.label)
  }
}

/// A 14×14 turning arc: the running status in the status colour, or a loading mark in a text colour. Still under Reduce
/// Motion (the arc alone still says "in progress").
struct Spinner: View {
  var color: Color = .statusWorking
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

  // The angle comes from the clock, not from a repeating implicit animation: such an animation also catches the view's
  // moves while a sheet slides in and keeps replaying them, so the arc drifted off its row.
  var body: some View {
    // At most 60 times a second (not each 120 Hz frame): enough for a 14 pt arc, half the body work on ProMotion.
    TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion)) { context in
      Path { p in p.addArc(center: CGPoint(x: 7, y: 7), radius: 4.5, startAngle: .degrees(-90), endAngle: .degrees(180), clockwise: false) }
        .stroke(color, style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
        .rotationEffect(.degrees(reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
    }
    .frame(width: 14, height: 14)
    .glyphScale(scale)
  }
}

extension View {
  /// A 14×14 glyph drawn at a larger text size: scaled, and laid out at the scaled size.
  func glyphScale(_ scale: CGFloat) -> some View { scaleEffect(scale).frame(width: 14 * scale, height: 14 * scale) }
}

/// The CLI's own logo, chrome-plated, or its first letter for the few CLIs without a logo; the terminal glyph in
/// `color` for a shell (as the desktop's AgentIcon, PRD v1.273).
struct AgentMark: View {
  let agent: String
  var size: CGFloat = 16
  /// The shell glyph's colour; the agents' marks are chrome in every theme.
  var color: Color = .textPrimary

  var body: some View {
    let info = Shared.agent(agent)
    Group {
      if agent == "shell" {
        Icon("square-terminal", size: size).foregroundStyle(color)
      } else if info.mark {
        Chrome(size: size) { Image("Agents/\(agent)").resizable().renderingMode(.template).scaledToFit() }
      } else {
        Chrome(size: size) {
          Text(String(info.name.prefix(1))).font(.system(size: size * 1.05, weight: .heavy)).minimumScaleFactor(0.5)
        }
      }
    }
    .accessibilityLabel(info.name)
  }
}

/// The silver of chrome-plated marks: light at the top left, a dark band across the middle, light again.
private let chromeSilver = LinearGradient(
  stops: [
    .init(color: Color(white: 1), location: 0),
    .init(color: Color(red: 0.831, green: 0.843, blue: 0.863), location: 0.26),
    .init(color: Color(red: 0.482, green: 0.498, blue: 0.525), location: 0.44),
    .init(color: Color(red: 0.204, green: 0.212, blue: 0.231), location: 0.5),
    .init(color: Color(red: 0.62, green: 0.635, blue: 0.663), location: 0.58),
    .init(color: Color(red: 0.945, green: 0.949, blue: 0.957), location: 0.76),
    .init(color: Color(red: 0.541, green: 0.557, blue: 0.584), location: 1)
  ],
  startPoint: UnitPoint(x: 4 / 24, y: 0),
  endPoint: UnitPoint(x: 20 / 24, y: 1)
)

/// Chrome plating for a mark's shape, the desktop's SVG lighting redrawn with SwiftUI's means: a slanted silver
/// gradient through the shape, a light rim on its top-left edges, a dark rim on its bottom-right ones and a small drop
/// shadow. The same in both themes.
private struct Chrome<Shape: View>: View {
  let size: CGFloat
  @ViewBuilder let shape: () -> Shape

  var body: some View {
    // One unit of the 24-unit mark, at least half a point so the rims survive on a small mark.
    let unit = max(size / 24, 0.5)
    chromeSilver
      .overlay(rim(.white.opacity(0.85), dx: unit, dy: unit))
      .overlay(rim(.black.opacity(0.4), dx: -unit, dy: -unit))
      .mask(shape())
      .frame(width: size, height: size)
      .shadow(color: .black.opacity(0.3), radius: unit * 0.55, y: unit * 0.6)
  }

  /// The edges the shape loses when moved by (dx, dy): its top left for a move down-right.
  private func rim(_ color: Color, dx: CGFloat, dy: CGFloat) -> some View {
    color.mask(ZStack { shape(); shape().offset(x: dx, y: dy).blendMode(.destinationOut) }.compositingGroup())
  }
}

/// +12 −3 in the diff colours; a zero side is left out.
struct Counts: View {
  let added: Int?
  let removed: Int?
  var style: TypeStyle = .caption

  var body: some View {
    HStack(spacing: 4) {
      if let added, added > 0 { Text("+\(added)").foregroundStyle(Color.diffAddFg) }
      if let removed, removed > 0 { Text("−\(removed)").foregroundStyle(Color.diffDelFg) }
    }
    .font(.mono(style, medium: true))
  }
}
