// The toolbar's usage meter and its popover (Figma 139J; src/renderer/session-meta/MetaChips.tsx MetersChip and
// UsageRows.tsx): the face is the shown session's vendor's most used window (`57%  5 小时`, `5h 用完 · 14:20 恢复` once
// used up), else its context, else the most used account's window; a click shows the session's context over every
// vendor's windows. Beside it 恢复后发送“继续” while a plan limit stopped the session (LimitResumeButton.tsx). Neutral
// meters only: near the limit is drawn heavier, never coloured.
import SwiftUI
import WaviKit

/// What the meter's face says.
enum MeterFace {
  case window(UsageWindow, vendor: CliAgent)
  case context(ContextUsage)
}

struct UsageMeter: View {
  let session: String
  let kind: AgentKind?
  @State private var open = false
  @Environment(Overlays.self) private var overlays
  @Environment(\.toolbarRoom) private var room

  private var model: UsageModel { .shared }

  /// The face for the shown session, or nil when there is nothing to show (the meter is left out). A plain terminal's
  /// vendor is the agent started in it by hand, while it runs (SessionHeader.tsx `shellAgent`, `agentIn`).
  static func face(session: String, kind: AgentKind?, now: Double) -> MeterFace? {
    let model = UsageModel.shared
    let kind = kind.flatMap { SessionInput.agentIn(session, kind: $0) }
    if let usage = model.sessionUsage(session, kind: kind), let top = UsageDisplay.topWindow(usage, now: now) {
      return .window(top, vendor: usage.vendor)
    }
    if let context = model.contexts[session] { return .context(context) }
    let current: CliAgent? = if case .agent(let agent)? = kind, agent.isUsageVendor { agent } else { nil }
    for usage in UsageDisplay.orderVendors(Array(model.usage.values), current: current, now: now) {
      if let top = UsageDisplay.topWindow(usage, now: now) { return .window(top, vendor: usage.vendor) }
    }
    return nil
  }

  var body: some View {
    TimelineView(.periodic(from: .now, by: 15)) { timeline in
      let now = timeline.date.timeIntervalSince1970 * 1000
      if let face = Self.face(session: session, kind: kind, now: now) {
        Button {
          open.toggle()
        } label: {
          label(face, now: now)
        }
        .labelStyle(.titleAndIcon)
        .help(Text("额度"))
        .accessibilityLabel(Text(verbatim: spoken(face, now: now)))
        .popover(isPresented: $open, arrowEdge: .bottom) {
          UsagePopover(session: session, kind: kind)
        }
        #if DEBUG
          .onAppear {
            UsageProbe.face = faceText(face, now: now)
            UsageProbe.setOpen = { [open = $open] in open.wrappedValue = $0 }
          }
          .onChange(of: faceText(face, now: now)) { _, text in UsageProbe.face = text }
          .onChange(of: open, initial: true) { _, shown in UsageProbe.popover = shown }
        #endif
      }
    }
    .onChange(of: open) { _, shown in if shown { model.refresh(all: false) } }
    // A usage notification's click (Notifier · NotificationClicks) opens the popover.
    .onChange(of: overlays.notice, initial: true) { _, tag in
      if tag == UsageModel.noticeTag { open = true }
    }
  }

  private func label(_ face: MeterFace, now: Double) -> some View {
    Label {
      HStack(spacing: 5) {
        switch face {
        case .window(let w, _):
          if w.percent >= 100 {
            Text(verbatim: UsageDisplay.usageChipText(w, now: now, lang: model.lang)).fontWeight(.semibold)
          } else {
            Text(verbatim: UsageDisplay.percentText(w.percent))
              .fontWeight(UsageDisplay.isHigh(w.percent) ? .semibold : .regular)
            if room == .full { Text(verbatim: windowName(face)).foregroundStyle(.secondary) }
          }
        case .context(let context):
          Text(verbatim: UsageDisplay.percentText(context.percent))
            .fontWeight(UsageDisplay.contextHigh(context) ? .semibold : .regular)
          if room == .full { Text("上下文").foregroundStyle(.secondary) }
        }
      }
      .monospacedDigit()
    } icon: {
      Image(systemName: "gauge.with.needle")
    }
  }

  private func windowName(_ face: MeterFace) -> String {
    guard case .window(let w, let vendor) = face else { return "" }
    return UsageDisplay.windowLabel(vendor, minutes: w.minutes, scope: w.scope, lang: model.lang)
  }

  /// The whole face in words, whatever the row has room for.
  private func spoken(_ face: MeterFace, now: Double) -> String {
    if case .context(let context) = face {
      return "\(UsageDisplay.percentText(context.percent)) \(String(ui: "上下文"))"
    }
    return faceText(face, now: now)
  }

  private func faceText(_ face: MeterFace, now: Double) -> String {
    switch face {
    case .window(let w, _):
      w.percent >= 100
        ? UsageDisplay.usageChipText(w, now: now, lang: model.lang)
        : "\(UsageDisplay.percentText(w.percent)) \(windowName(face))"
    case .context(let context): "\(UsageDisplay.percentText(context.percent)) context"
    }
  }
}

/// Figma 155B′: the session's context (`上下文 · 86%`, `172k / 200k`, a bar split where the agent compacts by
/// itself), then each vendor's windows, the session's vendor first, each bar split at now.
struct UsagePopover: View {
  let session: String
  let kind: AgentKind?

  private var model: UsageModel { .shared }

  var body: some View {
    TimelineView(.periodic(from: .now, by: 15)) { timeline in
      let now = timeline.date.timeIntervalSince1970 * 1000
      // A plain terminal's vendor is the agent started in it by hand (`agentIn`).
      let shown = kind.flatMap { SessionInput.agentIn(session, kind: $0) }
      let current: CliAgent? = if case .agent(let agent)? = shown, agent.isUsageVendor { agent } else { nil }
      let vendors = UsageDisplay.orderVendors(Array(model.usage.values), current: current, now: now)
      VStack(alignment: .leading, spacing: 0) {
        if let context = model.contexts[session] {
          ContextBlock(context: context)
          if !vendors.isEmpty {
            Divider().padding(.top, 16).padding(.bottom, 14)
          }
        }
        VStack(alignment: .leading, spacing: 18) {
          ForEach(vendors, id: \.vendor) { usage in
            VendorBlock(usage: usage, account: model.accounts[usage.vendor], now: now, lang: model.lang)
          }
        }
      }
      .padding(16)
      .frame(width: 320, alignment: .leading)
      #if DEBUG
        .onAppear { UsageProbe.popoverVendors = vendors.map(\.vendor.rawValue) }
      #endif
    }
  }
}

private struct ContextBlock: View {
  let context: ContextUsage

  var body: some View {
    let high = UsageDisplay.contextHigh(context)
    VStack(alignment: .leading, spacing: 2) {
      Text("上下文 · \(UsageDisplay.percentText(context.percent))")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
      Group {
        if let used = context.usedTokens, let window = context.windowTokens {
          Text(verbatim: "\(UsageDisplay.formatTokens(used)) / \(UsageDisplay.formatTokens(window))")
        } else {
          Text(verbatim: UsageDisplay.percentText(context.percent))
        }
      }
      .font(.system(size: 22, weight: high ? .bold : .semibold))
      .monospacedDigit()
      SplitBar(used: context.percent, mark: UsageDisplay.contextMark(context))
        .padding(.top, 10)
    }
  }
}

/// A vendor's name and plan over its windows; without figures, why there are none.
private struct VendorBlock: View {
  let usage: VendorUsage
  let account: UsageAccount?
  let now: Double
  let lang: Lang

  var body: some View {
    let status = UsageDisplay.vendorStatus(usage, account: account, now: now, lang: lang)
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 6) {
        Text(verbatim: usage.vendor.spec.label)
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(.secondary)
        if !status.text.isEmpty {
          Text(verbatim: status.text).font(.system(size: 11)).foregroundStyle(.tertiary)
        }
      }
      ForEach(Array(status.windows.enumerated()), id: \.offset) { _, w in
        WindowMeter(vendor: usage.vendor, window: w, now: now, lang: lang)
      }
    }
  }
}

/// A window in the popover (Figma 155B′): its row, the bar split at how much of the window's time has passed, and
/// under the split where the time is (`3 小时 42 分 / 5 小时`).
private struct WindowMeter: View {
  let vendor: CliAgent
  let window: UsageWindow
  let now: Double
  let lang: Lang

  var body: some View {
    let bar = UsageDisplay.paceBar(window, now: now)
    VStack(alignment: .leading, spacing: 5) {
      WindowRow(vendor: vendor, window: window, now: now, lang: lang)
      SplitBar(used: bar.used + bar.over, mark: bar.pace)
      if let pace = bar.pace, let text = UsageDisplay.windowNowText(window, now: now, lang: lang) {
        AtFraction(fraction: pace / 100) {
          Text(verbatim: text).font(.system(size: 11)).foregroundStyle(.tertiary).monospacedDigit().lineLimit(1)
        }
      }
    }
  }
}

/// One window: its name, when it resets, how much is used (heavier near the limit or ahead of the window's time).
struct WindowRow: View {
  let vendor: CliAgent
  let window: UsageWindow
  let now: Double
  let lang: Lang

  var body: some View {
    let heavy = UsageDisplay.isHigh(window.percent) || UsageDisplay.paceBar(window, now: now).ahead
    HStack(spacing: 12) {
      Text(verbatim: UsageDisplay.windowLabel(vendor, minutes: window.minutes, scope: window.scope, lang: lang))
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      if let reset = UsageDisplay.windowReset(window, now: now, lang: lang) {
        Text(verbatim: reset).foregroundStyle(.tertiary).lineLimit(1)
      }
      Text(verbatim: UsageDisplay.percentText(window.percent))
        .fontWeight(heavy ? .semibold : .regular)
        .frame(minWidth: 34, alignment: .trailing)
    }
    .font(.system(size: 13))
    .monospacedDigit()
  }
}

/// Figma 155B′: a 6-high bar, the used part in the text colour over a faint track. A mark (0–100) splits it into two
/// rounded pieces 3 apart on each side of a 2 × 16 line, so the line reads over the used part too.
struct SplitBar: View {
  let used: Double
  let mark: Double?
  private let height: CGFloat = 6
  private let lineHeight: CGFloat = 16
  private let gap: CGFloat = 3

  var body: some View {
    GeometryReader { geo in
      let width = geo.size.width
      let usedX = width * min(100, max(0, used)) / 100
      ZStack(alignment: .leading) {
        if let mark {
          let x = min(width - 1, max(1, width * min(100, max(0, mark)) / 100))
          piece(from: 0, to: x - gap, usedX: usedX)
          piece(from: x + gap, to: width, usedX: usedX)
          RoundedRectangle(cornerRadius: 1).fill(.primary).frame(width: 2, height: lineHeight).offset(x: x - 1)
        } else {
          piece(from: 0, to: width, usedX: usedX)
        }
      }
      .frame(width: width, height: lineHeight, alignment: .leading)
    }
    .frame(height: lineHeight)
    .accessibilityHidden(true)
  }

  /// One rounded piece from `start` to `end`, filled up to `usedX`.
  @ViewBuilder private func piece(from start: CGFloat, to end: CGFloat, usedX: CGFloat) -> some View {
    let length = end - start
    if length > 0 {
      Capsule().fill(.quaternary)
        .overlay(alignment: .leading) {
          Capsule().fill(.primary).frame(width: min(length, max(0, usedX - start)))
        }
        .clipShape(.capsule)
        .frame(width: length, height: height)
        .offset(x: start)
    }
  }
}

/// Puts its one view centred at `fraction` of the proposed width, kept inside it.
private struct AtFraction: Layout {
  let fraction: Double

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let size = subviews.first?.sizeThatFits(.unspecified) ?? .zero
    return CGSize(width: proposal.width ?? size.width, height: size.height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let view = subviews.first else { return }
    let size = view.sizeThatFits(.unspecified)
    let x = min(bounds.width - size.width, max(0, bounds.width * fraction - size.width / 2))
    view.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY), proposal: ProposedViewSize(size))
  }
}

/// 恢复后发送“继续” (PRD F11; LimitResumeButton.tsx): shown while the session's plan limit stopped it or a send is asked
/// for. The first click asks Wavi to type 继续 once the limit resets and then says when; the next calls it off.
struct LimitResumeButton: View {
  let session: String
  @Environment(StatusStore.self) private var status

  private var model: UsageModel { .shared }

  var body: some View {
    TimelineView(.periodic(from: .now, by: 15)) { timeline in
      let now = timeline.date.timeIntervalSince1970 * 1000
      // The glyph is read so a status change redraws the button.
      let _ = status.live(session).glyph
      let plan = model.armed[session]
      let stop = model.limitStop(session, now: now)
      if plan != nil || stop != nil {
        Toggle(
          isOn: Binding(get: { plan != nil }, set: { _ in model.toggle(session) })
        ) {
          Text(
            verbatim: plan.map { LimitResume.armedLabel($0.resetsAt, now: now, timing: model.timing, lang: model.lang) }
              ?? LimitResume.buttonLabel(model.lang))
        }
        .toggleStyle(.button)
        .help(
          Text(
            verbatim: LimitResume.hint((plan ?? stop)!.resetsAt, now: now, timing: model.timing, lang: model.lang)))
      }
    }
  }
}

#if DEBUG
  /// What the usage views show, for UsageCheck.
  @MainActor
  enum UsageProbe {
    static var face: String?
    static var popover = false
    static var popoverVendors: [String] = []
    /// Opens or closes the toolbar meter's popover.
    static var setOpen: ((Bool) -> Void)?
    static var pane: [String] = []
  }
#endif

/// 看板 · 进度's plan usage (Figma 142G, Overview.tsx `PlanUsage`): one chip per vendor with data, its mark, the pace
/// bar and the top window (`5h 57%`, `5h 用完 · 14:20 恢复`), each opening the popover with every vendor.
struct PlanUsage: View {
  private var model: UsageModel { .shared }

  var body: some View {
    TimelineView(.periodic(from: .now, by: 15)) { timeline in
      let now = timeline.date.timeIntervalSince1970 * 1000
      let vendors = UsageDisplay.orderVendors(Array(model.usage.values), current: nil, now: now)
      HStack(spacing: 14) {
        ForEach(vendors, id: \.vendor) { usage in
          if let top = UsageDisplay.topWindow(usage, now: now) {
            PlanUsageChip(usage: usage, top: top, now: now)
          }
        }
      }
    }
  }
}

private struct PlanUsageChip: View {
  let usage: VendorUsage
  let top: UsageWindow
  let now: Double
  @State private var open = false

  private var model: UsageModel { .shared }

  var body: some View {
    let bar = UsageDisplay.paceBar(top, now: now)
    let window = UsageDisplay.windowLabel(usage.vendor, minutes: top.minutes, scope: top.scope, lang: model.lang)
    Button {
      open.toggle()
    } label: {
      HStack(spacing: 6) {
        AgentMark(agent: AgentMarkKind(.agent(usage.vendor)), size: 14)
        if !bar.exhausted { PaceBarView(bar: bar) }
        if bar.exhausted {
          Text(verbatim: UsageDisplay.usageChipText(top, now: now, lang: model.lang)).fontWeight(.semibold)
        } else {
          Text(verbatim: "\(window) \(UsageDisplay.percentText(top.percent))")
            .fontWeight(UsageDisplay.isHigh(top.percent) ? .semibold : .regular)
            .foregroundStyle(UsageDisplay.isHigh(top.percent) ? .primary : .secondary)
        }
      }
      .font(.system(size: 12))
      .monospacedDigit()
      .contentShape(.rect)
    }
    .buttonStyle(.stateText)
    .accessibilityLabel(
      Text(
        verbatim: bar.exhausted
          ? String(ui: "\(UsageDisplay.vendorLabel(usage.vendor)) 额度 \(window)已用完")
          : String(ui: "\(UsageDisplay.vendorLabel(usage.vendor)) 额度 \(window)已用 \(Int(top.percent.rounded()))%"))
    )
    .popover(isPresented: $open, arrowEdge: .bottom) {
      UsagePopover(session: "", kind: nil)
    }
    .onChange(of: open) { _, shown in if shown { model.refresh(all: false) } }
  }
}

/// The chip's 28 × 4 bar (Figma 33F · A, MetaChips.tsx `PaceMeter`): under the used part, how much of the window's time
/// has passed; `over` after the used part is drawn heavier.
private struct PaceBarView: View {
  let bar: PaceBar

  var body: some View {
    ZStack(alignment: .leading) {
      Capsule().fill(.quaternary)
      if let pace = bar.pace {
        Capsule().fill(.tertiary).frame(width: 28 * pace / 100)
      }
      Capsule().fill(.secondary).frame(width: 28 * bar.used / 100)
      if bar.over > 0 {
        Capsule().fill(.primary).frame(width: 28 * bar.over / 100).offset(x: 28 * bar.used / 100)
      }
    }
    .frame(width: 28, height: 4)
    .accessibilityHidden(true)
  }
}
