// The reasoning effort popover (PRD F23 v1.362): a switch stretched into a slider — the system switch's accent track
// and white knob, dragged across one detent per level, the levels named under it. The knob widens while held, gives a
// squash and a haptic tick at each detent it passes, and springs onto the nearest one when let go; a click on the track
// or a name jumps there; ← → step it.
import AppKit
import SwiftUI
import WaviKit

struct EffortPanel: View {
  /// The agent's levels, lowest first.
  let levels: [String]
  let picked: String
  let choose: (String) -> Void

  var body: some View {
    EffortSlider(levels: levels, picked: picked, choose: choose)
      .padding(EdgeInsets(top: 18, leading: 18, bottom: 12, trailing: 18))
      .frame(width: 320)
  }
}

private struct EffortSlider: View {
  let levels: [String]
  let picked: String
  let choose: (String) -> Void
  /// Where the knob is while it is dragged (0…1); nil when it rests on the pick.
  @State private var drag: CGFloat?
  @State private var pressed = false
  @State private var hovered: Int?
  /// Counts the detents passed, for the knob's squash.
  @State private var ticks = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colorScheme

  private static let trackHeight: CGFloat = 28
  private static let knobHeight: CGFloat = 24
  private static let knobWidth: CGFloat = 40
  /// The knob's centre at the ends: the track's inset plus half the knob.
  private static let edge: CGFloat = 2 + knobWidth / 2

  private var last: Int { max(levels.count - 1, 1) }
  private var index: Int { levels.firstIndex(of: picked) ?? 0 }
  private var fraction: CGFloat { drag ?? CGFloat(index) / CGFloat(last) }
  private var live: Int { nearest(fraction) }
  private var spring: Animation? { reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.62) }

  var body: some View {
    VStack(spacing: 8) {
      GeometryReader { geometry in
        track(width: geometry.size.width)
      }
      .frame(height: Self.trackHeight)
      GeometryReader { geometry in
        names(width: geometry.size.width)
      }
      .frame(height: 16)
    }
    .focusable()
    .focusEffectDisabled()
    .onKeyPress(.leftArrow) { step(-1) }
    .onKeyPress(.rightArrow) { step(1) }
    .accessibilityElement()
    .accessibilityLabel(Text("推理强度"))
    .accessibilityValue(Text(Effort.title(levels.indices.contains(live) ? levels[live] : picked)))
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: _ = step(1)
      case .decrement: _ = step(-1)
      @unknown default: break
      }
    }
  }

  private func track(width: CGFloat) -> some View {
    let span = max(width - 2 * Self.edge, 1)
    let centre = Self.edge + span * fraction
    let knobWidth = Self.knobWidth + (pressed ? 10 : 0)
    return ZStack(alignment: .leading) {
      Capsule().fill(off)
      Capsule().fill(Color.accentColor).frame(width: centre + Self.edge)
      ForEach(levels.indices, id: \.self) { level in
        let under = CGFloat(level) / CGFloat(last) <= fraction + 0.001
        Circle()
          .fill(under ? AnyShapeStyle(.white.opacity(0.55)) : AnyShapeStyle(offDot))
          .frame(width: 4, height: 4)
          .scaleEffect(hovered == level && level != live ? 1.8 : 1)
          // Only the dot springs with the pointer: on the whole track it took the knob along, which lagged behind it.
          .animation(spring, value: hovered)
          .position(x: Self.edge + span * CGFloat(level) / CGFloat(last), y: Self.trackHeight / 2)
      }
      Capsule()
        .fill(.white)
        .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
        .overlay(Capsule().strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
        .frame(width: knobWidth, height: Self.knobHeight)
        .keyframeAnimator(initialValue: CGSize(width: 1, height: 1), trigger: ticks) { content, scale in
          content.scaleEffect(x: scale.width, y: scale.height)
        } keyframes: { _ in
          KeyframeTrack {
            SpringKeyframe(CGSize(width: 1.18, height: 0.84), duration: 0.12)
            SpringKeyframe(CGSize(width: 0.96, height: 1.04), duration: 0.14)
            SpringKeyframe(CGSize(width: 1, height: 1), duration: 0.16)
          }
        }
        .position(x: centre, y: Self.trackHeight / 2)
    }
    .frame(height: Self.trackHeight)
    .contentShape(.capsule)
    .gesture(
      DragGesture(minimumDistance: 0)
        .onChanged { value in
          if !pressed {
            hovered = nil
            withAnimation(spring) { pressed = true }
          }
          // A press that has not moved is a click: it jumps on release.
          guard drag != nil || abs(value.translation.width) > 3 else { return }
          let before = live
          drag = Self.clamp((value.location.x - Self.edge) / span)
          if live != before { tick() }
        }
        .onEnded { value in
          let target = drag.map(nearest) ?? nearest(Self.clamp((value.location.x - Self.edge) / span))
          if drag == nil && target != index { tick() }
          withAnimation(spring) {
            drag = nil
            pressed = false
            if levels[target] != picked { choose(levels[target]) }
          }
        }
    )
    .onContinuousHover { phase in
      switch phase {
      // While held, the knob shows where it goes.
      case .active(let point): hovered = pressed ? nil : nearest(Self.clamp((point.x - Self.edge) / span))
      case .ended: hovered = nil
      }
    }
  }

  private func names(width: CGFloat) -> some View {
    let span = max(width - 2 * Self.edge, 1)
    return ZStack {
      ForEach(levels.indices, id: \.self) { level in
        Button {
          guard levels[level] != picked else { return }
          tick()
          withAnimation(spring) { choose(levels[level]) }
        } label: {
          Text(Effort.title(levels[level]))
            .font(.system(size: 11, weight: level == live ? .semibold : .regular))
            .foregroundStyle(level == live || level == hovered ? .primary : .secondary)
            .fixedSize()
        }
        .buttonStyle(.plain)  // plain: the level's name under its detent
        .position(x: Self.edge + span * CGFloat(level) / CGFloat(last), y: 8)
      }
    }
  }

  private var off: Color { .primary.opacity(colorScheme == .dark ? 0.14 : 0.10) }
  private var offDot: Color { .primary.opacity(colorScheme == .dark ? 0.38 : 0.28) }

  private func nearest(_ fraction: CGFloat) -> Int { min(max(Int((fraction * CGFloat(last)).rounded()), 0), last) }

  private static func clamp(_ value: CGFloat) -> CGFloat { min(max(value, 0), 1) }

  /// A detent passed: the knob squashes and the trackpad ticks.
  private func tick() {
    if !reduceMotion { ticks += 1 }
    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
  }

  private func step(_ by: Int) -> KeyPress.Result {
    let target = min(max(index + by, 0), levels.count - 1)
    guard target != index else { return .handled }
    tick()
    withAnimation(spring) { choose(levels[target]) }
    return .handled
  }
}
