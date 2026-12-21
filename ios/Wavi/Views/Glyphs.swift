// Small marks used everywhere: the status glyph (Figma 「IOS设计体系」 Status Glyph `2622:42` — each state its own SF
// Symbol shape, never colour alone), the agent's mark (Agent Mark `2621:205`, in colour as on the native Mac) and +/− counts.
import SwiftUI

/// A 20×20 slot with the state's symbol at 15 pt medium: progress (running, turning), an exclamation mark (needs you),
/// a check (done), a cross (error), a ring (idle), a stop (exited).
struct StatusGlyph: View {
  let status: SessionStatus
  @ScaledMetric(relativeTo: .subheadline) private var side: CGFloat = 20

  var body: some View {
    let (name, color): (String, Color) = switch status {
    case .running: ("progress.indicator", .statusWorking)
    case .needsYou: ("exclamationmark.circle.fill", .statusAttention)
    case .doneUnread: ("checkmark.circle.fill", .statusDone)
    case .error: ("xmark.circle.fill", .statusError)
    case .idle: ("circle", .statusIdle)
    case .exited: ("stop.circle", .statusIdle)
    }
    Image(systemName: name)
      .font(.subheadline.weight(.medium))
      .foregroundStyle(color)
      .symbolEffect(.rotate, options: .repeat(.continuous), isActive: status == .running)
      .frame(width: side, height: side)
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

/// The CLI's own logo — in its brand colours where the pack has them, otherwise in the text colour (the asset says which,
/// PRD v1.336 / v1.372) — the terminal symbol for a shell, the first letter for the few CLIs without a logo.
struct AgentMark: View {
  let agent: String
  var size: CGFloat = 16
  var color: Color = .textPrimary

  var body: some View {
    let info = Shared.agent(agent)
    Group {
      if agent == "shell" {
        Icon("apple.terminal", size: size)
      } else if info.mark {
        Image("Agents/\(agent)").renderingMode(info.color ? .original : .template).resizable().scaledToFit().frame(width: size, height: size)
      } else {
        Text(String(info.name.prefix(1))).font(.fixed(size * 0.68, medium: true))
          .frame(width: size, height: size)
          .background(Color.fillSubtle, in: RoundedRectangle(cornerRadius: 3))
      }
    }
    .foregroundStyle(color)
    .accessibilityLabel(info.name)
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
