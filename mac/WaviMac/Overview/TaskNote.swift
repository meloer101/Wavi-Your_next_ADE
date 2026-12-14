// One card on the 任务 board (Figma 139P, src/renderer/tasks/Note.tsx): a status-coloured note at 65 % and up, a
// one-line chip below, a dot far out. The metrics are 139P's at 100 % times the board's scale, so text is drawn at its
// size instead of a scaled bitmap. Status is the glyph's shape and the action line's words as well as the colour.
import AppKit
import SwiftUI
import WaviKit

/// 139P's note look in one place.
enum TaskNoteStyle {
  static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(
      srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
      blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
  }

  static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(nsColor: .dynamic(light: rgb(light), dark: rgb(dark)))
  }

  /// The note's width as 139P draws it; the layout's 220 keeps the pitch (290) and the links run in the gap.
  static let width: CGFloat = 240
  static let height: CGFloat = 85
  static let parentHeight: CGFloat = 110
  static let radius: CGFloat = 12

  /// Card fill and its meta colour per state (139P card/*).
  static func fill(_ state: TaskState) -> Color {
    switch state {
    case .working: pair(0xE4F3FF, 0x14263D)
    case .done: pair(0xE2F8E8, 0x0E2C1A)
    case .attention: pair(0xFFE9F3, 0x371A27)
    case .error: pair(0xFFEAE7, 0x3A1B19)
    case .idle, .canceled: pair(0xF1F1F1, 0x252525)
    }
  }

  static func meta(_ state: TaskState) -> Color {
    switch state {
    case .working: pair(0x315C92, 0x99C1F4)
    case .done: pair(0x1F6B41, 0x91CEA6)
    case .attention: pair(0x834160, 0xE9A8C3)
    case .error: pair(0x8A423D, 0xF0A9A2)
    case .idle, .canceled: pair(0x5B5B5B, 0xBEBEBE)
    }
  }

  /// A child's segment and the far-out dot (system status colours).
  static func mark(_ state: TaskState) -> Color {
    switch state {
    case .working: pair(0x007AFF, 0x0A84FF)
    case .done: pair(0x34C759, 0x30D158)
    case .attention: pair(0xBF38B0, 0xD95CCC)
    case .error: Color(nsColor: .systemRed)
    case .idle, .canceled: pair(0xAEAEB2, 0x636366)
    }
  }

  static let border = Color(
    nsColor: .dynamic(light: rgb(0x000000, 0x12 / 255), dark: rgb(0xFFFFFF, 0x14 / 255)))
  static let highlight = Color(
    nsColor: .dynamic(light: rgb(0xFFFFFF, 0xB3 / 255), dark: rgb(0xFFFFFF, 0x0F / 255)))
  static let shadow = Color(
    nsColor: .dynamic(light: rgb(0x000000, 0x14 / 255), dark: rgb(0x000000, 0x59 / 255)))
  static let pinFill = Color(nsColor: .dynamic(light: .white, dark: rgb(0x2C2C2E)))
  static let pinBorder = Color(
    nsColor: .dynamic(light: rgb(0x000000, 0x1F / 255), dark: rgb(0xFFFFFF, 0x1F / 255)))
  static let pinShadow = Color(
    nsColor: .dynamic(light: rgb(0x000000, 0x1F / 255), dark: rgb(0x000000, 0x66 / 255)))
  /// The canvas's dots and the links (139P).
  static let dots = Color(
    nsColor: .dynamic(light: rgb(0x000000, 0.10), dark: rgb(0xFFFFFF, 0.10)))
  static let link = Color(
    nsColor: .dynamic(light: rgb(0x000000, 0.22), dark: rgb(0xFFFFFF, 0.22)))
}

extension TaskState {
  /// The glyph a card in this state shows (Note.tsx GLYPH_OF): canceled draws the exited shape.
  var glyph: SessionStatus {
    switch self {
    case .idle: .idle
    case .working: .running
    case .attention: .waiting
    case .done: .done
    case .error: .error
    case .canceled: .exited
    }
  }

  /// The card's state word (Note.tsx `states`), its accessibility value.
  var word: String {
    switch self {
    case .idle: String(ui: "待派发")
    case .working: String(ui: "进行中")
    case .attention: String(ui: "等你处理")
    case .done: String(ui: "已完成")
    case .error: String(ui: "出错")
    case .canceled: String(ui: "已取消")
    }
  }
}

extension TaskActionLine {
  /// What the line says (Note.tsx `useActionText`).
  var text: String {
    switch self {
    case .waiting(let count): String(ui: "\(count) 个子任务等你处理")
    case .text(let said): said
    case .failed(let reason): reason
    case .key(let key):
      switch key {
      case .unassigned: String(ui: "待派发")
      case .done: String(ui: "已完成")
      case .doneReview: String(ui: "已完成 · 等你审阅")
      case .canceled: String(ui: "已取消")
      case .working: String(ui: "进行中")
      case .idle: String(ui: "空闲")
      case .error: String(ui: "出错")
      }
    }
  }
}

/// What a note needs besides its card: its children's segments and how many below wait on the user.
struct TaskNoteInfo {
  var segments: [TaskState] = []
  var progress: (done: Int, total: Int) = (0, 0)
  var waiting = 0
}

struct TaskNote: View {
  let card: TaskCardState
  let drawing: TaskDrawing
  let parent: Bool
  let info: TaskNoteInfo
  /// Screen size of the note (or chip) and the board's scale.
  let size: CGSize
  let scale: CGFloat
  let selected: Bool
  let dimmed: Bool
  let dragging: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var state: TaskState { card.state }

  private var line: TaskActionLine {
    var line = TaskActionLine.of(
      card.task, state: state, session: card.session?.status, currentAction: card.session?.action,
      lastReply: nil, waitingBelow: info.waiting)
    // 139P's error card says what failed after the word.
    if case .key(.error) = line, let action = card.session?.action, !action.isEmpty {
      line = .failed(String(ui: "出错：\(action)"))
    }
    return line
  }

  var body: some View {
    Group {
      switch drawing {
      case .dot:
        Circle().fill(TaskNoteStyle.mark(state))
          .frame(width: 16 * scale, height: 16 * scale)
          .frame(width: size.width, height: size.height)
      case .chip: chip
      case .note: note
      }
    }
    .opacity(dimmed ? 0.28 : state == .canceled ? 0.55 : 1)
    // A new state's colour and a cancel's fade ease in (220 ms; 120 ms with 减少动态效果).
    .animation(.easeOut(duration: reduceMotion ? 0.12 : 0.22), value: state)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: "#\(Int(card.task.seq)) \(card.task.title)"))
    .accessibilityValue(Text(verbatim: state.word))
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
  }

  private func plate<Content: View>(_ content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: TaskNoteStyle.radius * scale, style: .continuous)
    return
      content
      .frame(width: size.width, height: size.height, alignment: .topLeading)
      .background {
        shape.fill(TaskNoteStyle.fill(state))
          // The inner top highlight (inset 0 1 0): the edge's top only.
          .overlay(
            shape.inset(by: 1).strokeBorder(
              LinearGradient(
                stops: [.init(color: TaskNoteStyle.highlight, location: 0), .init(color: .clear, location: 0.08)],
                startPoint: .top, endPoint: .bottom), lineWidth: 1)
          )
          .overlay(shape.strokeBorder(TaskNoteStyle.border, lineWidth: 1))
          .shadow(
            color: dragging ? TaskNoteStyle.pinShadow : TaskNoteStyle.shadow, radius: (dragging ? 8 : 1.5) * scale,
            y: (dragging ? 4 : 1) * scale)
      }
      .overlay {
        if selected {
          RoundedRectangle(cornerRadius: (TaskNoteStyle.radius + 4) * scale, style: .continuous)
            .strokeBorder(Color.secondary, lineWidth: 2)
            .padding(-4 * scale)
        }
      }
      .scaleEffect(dragging ? 1.02 : 1)
  }

  private var chip: some View {
    plate(
      HStack(spacing: 8 * scale) {
        StatusGlyph(status: state.glyph, size: 12 * scale)
        Text(verbatim: card.task.title)
          .font(.system(size: 11 * scale, weight: .semibold))
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        if let agent = card.session?.agent { AgentMark(agent: agent, size: 14 * scale) }
      }
      .padding(.horizontal, 10 * scale)
      .frame(maxHeight: .infinity))
  }

  private var note: some View {
    let line = line
    let failed: Bool = {
      if case .failed = line { return true }
      return false
    }()
    let attention: Bool = {
      if case .waiting = line { return true }
      return state == .attention
    }()
    let metaColor = TaskNoteStyle.meta(state)
    return plate(
      VStack(alignment: .leading, spacing: 4 * scale) {
        HStack(spacing: 6 * scale) {
          StatusGlyph(status: state.glyph, size: 13 * scale)
            .frame(width: 16 * scale, height: 16 * scale)
          HStack(spacing: 0) {
            Text(verbatim: "#\(Int(card.task.seq))")
            if let since = timeSince {
              Text(verbatim: " · ")
              ElapsedText(since: since)
            }
          }
          .font(.system(size: 12 * scale).monospacedDigit())
          .foregroundStyle(metaColor)
          .lineLimit(1)
        }
        Text(verbatim: card.task.title)
          .font(.system(size: 14 * scale, weight: .medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
        Text(verbatim: line.text)
          .font(.system(size: 12 * scale))
          .foregroundStyle(
            failed
              ? AnyShapeStyle(Color(nsColor: .systemRed))
              : attention ? AnyShapeStyle(SessionStatus.waiting.tint) : AnyShapeStyle(metaColor)
          )
          .lineLimit(failed ? 2 : 1)
          .help(failed ? line.text : "")
        if parent {
          HStack(spacing: 4 * scale) {
            ForEach(Array(info.segments.enumerated()), id: \.offset) { _, segment in
              RoundedRectangle(cornerRadius: 2 * scale)
                .fill(TaskNoteStyle.mark(segment))
                .frame(width: 16 * scale, height: 4 * scale)
            }
            Spacer(minLength: 0)
            Text(verbatim: "\(info.progress.done)/\(info.progress.total)")
              .font(.system(size: 11 * scale).monospacedDigit())
              .foregroundStyle(metaColor)
          }
          .frame(height: 16 * scale)
        }
      }
      .padding(.top, 16 * scale)
      .padding(.horizontal, 12 * scale)
      .padding(.bottom, 12 * scale)
    )
    .overlay(alignment: .top) {
      if let agent = card.session?.agent {
        AgentMark(agent: agent, size: 16 * scale)
          .frame(width: 24 * scale, height: 24 * scale)
          .background {
            Circle().fill(TaskNoteStyle.pinFill)
              .overlay(Circle().strokeBorder(TaskNoteStyle.pinBorder, lineWidth: 1))
              .shadow(color: TaskNoteStyle.pinShadow, radius: 1 * scale, y: 1 * scale)
          }
          .offset(y: -12 * scale)
      }
    }
  }

  /// The meta row's time: the bound session's, else how long ago a card done by hand was marked (Note.tsx `timeOf`).
  private var timeSince: Double? {
    if let session = card.session { return session.since }
    return state == .done ? card.task.updatedAt : nil
  }
}

/// A card's motion (Note.module.css): a root lands (scale 1.06, −2°, 380 ms), a child slides down out of its parent
/// (60 ms apart), the pin's drop presses the card 1 pt (160 ms, half a slide in), a cancel gives it (.96, 200 ms), a
/// card that finishes pops once (the TS pops its status glyph). With 减少动态效果 a new card only fades in (120 ms) and
/// the rest stays still.
struct TaskNoteMotion: ViewModifier {
  let cue: TaskNoteCue?
  let reduce: Bool

  struct Pose {
    var scale = 1.0
    var angle = 0.0
    var y = 0.0
    var opacity = 1.0
  }

  /// Where the card starts, what it passes on the way back (nil: a third of the way), how long it waits and moves.
  private struct Script {
    var from = Pose()
    var peak: Double?
    var peakY: Double?
    var delay = 0.0
    var duration = 0.0
  }

  private static let shortest = 0.001

  private static func script(_ cue: TaskNoteCue?, reduce: Bool) -> Script {
    guard let cue else { return Script() }
    let entering: Bool
    var script = Script()
    switch cue.kind {
    case .land:
      entering = true
      script = Script(from: Pose(scale: 1.06, angle: -2, opacity: 0), duration: 0.38)
    case .slide(let order):
      entering = true
      script = Script(from: Pose(y: -16, opacity: 0), delay: Double(order) * 0.06, duration: 0.32)
    case .pin:
      entering = false
      script = Script(peakY: 1, delay: 0.19, duration: 0.16)
    case .done:
      entering = false
      script = Script(peak: 1.04, duration: 0.3)
    case .cancel:
      entering = false
      script = Script(peak: 0.96, duration: 0.2)
    }
    guard reduce else { return script }
    return entering ? Script(from: Pose(opacity: 0), duration: 0.12) : Script()
  }

  func body(content: Content) -> some View {
    let s = Self.script(cue, reduce: reduce)
    content.keyframeAnimator(initialValue: Pose(), trigger: cue?.count ?? 0) { view, pose in
      view.scaleEffect(pose.scale).rotationEffect(.degrees(pose.angle)).offset(y: pose.y).opacity(pose.opacity)
    } keyframes: { _ in
      Self.keyframes(s)
    }
  }

  #if DEBUG
    /// TaskBoardCheck: the motion a cue plays, to sample its poses.
    static func timeline(_ cue: TaskNoteCue?, reduce: Bool) -> KeyframeTimeline<Pose> {
      let s = script(cue, reduce: reduce)
      return KeyframeTimeline(initialValue: Pose()) { keyframes(s) }
    }
  #endif

  @KeyframesBuilder<Pose>
  private static func keyframes(_ s: Script) -> some Keyframes<Pose> {
    let peak = s.peak ?? (s.from.scale + (1 - s.from.scale) / 3)
    let peakY = s.peakY ?? (s.from.y * 2 / 3)
    // A LinearKeyframe or CubicKeyframe of zero duration makes the whole track NaN from then on (macOS 26.3), and a
    // NaN scale aborts the app in -[NSView setFrameTransform:]; so no keyframe gets less than a millisecond (the
    // springs too: none has been seen to go NaN, but a cue without motion gives them 0 as well).
    let delay = max(s.delay, shortest)
    let lead = max(s.duration * 0.4, shortest)
    let fade = max(min(s.duration, 0.2), shortest)
    let settle = max(s.duration * 0.6, shortest)
    let turn = max(s.duration, shortest)
    KeyframeTrack(\.scale) {
      MoveKeyframe(s.from.scale)
      LinearKeyframe(s.from.scale, duration: delay)
      CubicKeyframe(peak, duration: lead)
      SpringKeyframe(1, duration: settle, spring: .snappy)
    }
    KeyframeTrack(\.angle) {
      MoveKeyframe(s.from.angle)
      LinearKeyframe(s.from.angle, duration: delay)
      SpringKeyframe(0, duration: turn, spring: .snappy)
    }
    KeyframeTrack(\.y) {
      MoveKeyframe(s.from.y)
      LinearKeyframe(s.from.y, duration: delay)
      CubicKeyframe(peakY, duration: lead)
      SpringKeyframe(0, duration: settle, spring: .snappy)
    }
    KeyframeTrack(\.opacity) {
      MoveKeyframe(s.from.opacity)
      LinearKeyframe(s.from.opacity, duration: delay)
      LinearKeyframe(1, duration: fade)
    }
  }
}
