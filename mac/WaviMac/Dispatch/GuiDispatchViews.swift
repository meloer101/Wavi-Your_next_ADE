// A GUI dispatcher's dispatch in its chat (PRD F21, Figma 169A/B and 148G–I; src/renderer/gui/Dispatch.tsx): the turn's
// `wavi run` calls as one fan-out graph — the dispatcher's node on the left, a round node per session it named on the
// right, asking for 拒绝 / 开始 while they wait (169B), alive once they run (169A) —, Wavi's notice of what started as a
// quiet line, a child's report as a card (148H), and over the composer a members strip, folded to one line with what
// needs you (148H) or open to a row per session (148I), then the reports that wait for 送进去. The graph and the strip read one view
// (WaviKit DispatchGui), so they never disagree. The views below take values; the `Gui…` wrappers read the hub, the
// workspace and the status store.
import SwiftUI
import WaviKit

// MARK: - The hub's view of a dispatcher's children

extension DispatchHub {
  /// Every session as DispatchGui reads it: its saved fields and its live status.
  func dispatchChildren(_ status: StatusStore?) -> [DispatchChild] {
    store.file.sessions.map { s in
      let state = status?.state(s.id)
      return DispatchChild(
        id: s.id, agent: s.kind.agent, title: s.title, status: state?.status ?? .idle,
        exited: state?.phase == .exited, startedAt: s.startedAt,
        lastActivityAt: state?.lastActivityAt ?? s.lastActivityAt, finishedAt: state?.finishedAt,
        turnStartedAt: state?.turnStartedAt, statusSince: state?.statusSince, currentAction: state?.currentAction,
        model: s.dispatchModel, dispatchedBy: s.dispatchedBy)
    }
  }

  func dispatchView(ids: [String], facts: DispatchChatFacts, status: StatusStore?) -> DispatchView {
    DispatchGui.view(
      DispatchViewInput(
        ids: ids, sessions: dispatchChildren(status), confirms: confirms, changes: childChanges,
        reported: facts.reported, outcomes: facts.outcomeTuples))
  }
}

/// Opens a session from inside a chat (a node, a report's 打开会话); nil where nothing can be opened (the shots).
private struct OpenSessionKey: EnvironmentKey {
  static let defaultValue: (@MainActor (String) -> Void)? = nil
}

extension EnvironmentValues {
  var openSession: (@MainActor (String) -> Void)? {
    get { self[OpenSessionKey.self] }
    set { self[OpenSessionKey.self] = newValue }
  }
}

// MARK: - Words

enum DispatchWords {
  static func state(_ state: DispatchNode.State) -> String {
    switch state {
    case .pending: String(ui: "等你点开始")
    case .working: String(ui: "运行中")
    case .attention: String(ui: "等你处理")
    case .done: String(ui: "已完成")
    case .error: String(ui: "出错")
    case .exited: String(ui: "已退出")
    }
  }

  /// The status glyph a node's state is drawn with.
  static func glyph(_ state: DispatchNode.State) -> SessionStatus {
    switch state {
    case .pending: .idle
    case .working: .running
    case .attention: .waiting
    case .done: .done
    case .error: .error
    case .exited: .exited
    }
  }

  /// `40 秒` · `6 分钟` · `2 小时`.
  static func elapsed(_ ms: Double) -> String {
    let seconds = max(0, Int(ms / 1000))
    if seconds < 60 { return String(ui: "\(seconds) 秒") }
    if seconds < 3600 { return String(ui: "\(seconds / 60) 分钟") }
    return String(ui: "\(seconds / 3600) 小时")
  }

  /// How long a node has run (or ran), from its clock.
  static func time(_ node: DispatchNode, now: Double) -> String? {
    guard let since = node.since else { return nil }
    return elapsed((node.until ?? now) - since)
  }

  /// `+84 −3 · 2 个文件` with the counts coloured.
  static func changes(_ text: String) -> Text {
    var out = Text(verbatim: "")
    for (i, part) in text.components(separatedBy: " ").enumerated() {
      let piece = (i == 0 ? "" : " ") + part
      if part.hasPrefix("+") {
        out = out + Text(verbatim: piece).foregroundStyle(.green)
      } else if part.hasPrefix("−") || part.hasPrefix("-") {
        out = out + Text(verbatim: piece).foregroundStyle(.red)
      } else {
        out = out + Text(verbatim: piece).foregroundStyle(.secondary)
      }
    }
    return out
  }
}

// MARK: - The graph (Figma 169A / 169B)

/// What the graph draws besides the view: the dispatcher's agent, where requests start from, and the requests' kinds.
struct DispatchGraphModel {
  var view: DispatchView
  /// The dispatcher's agent, drawn in its node.
  var dispatcherAgent: CliAgent?
  /// `基于 main`, or `当前改动的快照`: said while requests wait for 开始.
  var base: String?
  /// A `wavi adopt` request's session, by id: since when it has run (169B 已在运行 4 分钟).
  var adoptedSince: [String: Double] = [:]
  var now: Double
}

/// The nodes' circles by id (`DispatchGraphCard.root` for the dispatcher), for the lines drawn under them.
private struct NodeAnchors: PreferenceKey {
  static let defaultValue: [String: Anchor<CGRect>] = [:]
  static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
    value.merge(nextValue()) { $1 }
  }
}

/// The turn's `wavi run` calls as a fan-out graph (Figma 169): the dispatcher's round node on the left, a round node
/// per session it named with a ring in its status, a curve to each coloured by its status (dashed while it works or
/// waits for 开始), and the sessions a child dispatched in turn hanging under it. While requests wait, a head line
/// says what they are and 拒绝 / 开始 sit under the graph (169B). A node opens its session.
struct DispatchGraphCard: View {
  let model: DispatchGraphModel
  var decide: (Bool) -> Void = { _ in }

  fileprivate static let root = "\u{0}dispatcher"
  private var view: DispatchView { model.view }
  private var waiting: Bool { !view.waiting.isEmpty }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if waiting { header }
      graph
      if waiting { footer }
    }
    .font(.system(size: 13))
    .padding(.vertical, 6)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("dispatch-graph")
  }

  private var graph: some View {
    HStack(alignment: .center, spacing: 0) {
      dispatcher
      Color.clear.frame(width: 152, height: 1)
      VStack(alignment: .leading, spacing: 22) {
        ForEach(view.nodes, id: \.id) { node in
          VStack(alignment: .leading, spacing: 16) {
            NodeRow(node: node, size: 36, adoptedSince: model.adoptedSince[node.id], now: model.now)
            ForEach(node.children, id: \.id) { child in
              NodeRow(node: child, size: 28, adoptedSince: nil, now: model.now)
                .padding(.leading, 100)
            }
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .backgroundPreferenceValue(NodeAnchors.self) { anchors in
      GeometryReader { geo in
        DispatchLines(nodes: view.nodes, frames: anchors.mapValues { geo[$0] })
      }
    }
  }

  private var starts: Int { view.waiting.filter { !$0.isAdopt }.count }
  private var adopts: Int { view.waiting.filter(\.isAdopt).count }

  private var header: some View {
    HStack(spacing: 8) {
      Image(systemName: "person.fill").font(.system(size: 11)).foregroundStyle(.secondary)
      Text(verbatim: Dispatch.graphHead(starts: starts, adopts: adopts, lang: AppLang.lang))
        .fontWeight(.semibold).lineLimit(1)
      if let base = model.base { Text(verbatim: base).foregroundStyle(.tertiary).font(.system(size: 12)).lineLimit(1) }
    }
  }

  /// The dispatcher's node, 派活方 under it (and the same height of nothing over it, so the circle stays centred);
  /// its badge counts the reports that reached the chat.
  private var dispatcher: some View {
    VStack(spacing: 6) {
      dispatcherLabel.hidden()
      ZStack {
        Circle().fill(Color.primary.opacity(0.05))
        Circle().strokeBorder(Color(nsColor: .tertiaryLabelColor), lineWidth: 1.5)
        if let agent = model.dispatcherAgent { AgentMark(agent: AgentMarkKind(.agent(agent)), size: 20) }
      }
      .frame(width: 44, height: 44)
      .anchorPreference(key: NodeAnchors.self, value: .bounds) { [Self.root: $0] }
      .overlay(alignment: .topTrailing) {
        if view.reports > 0 {
          Text(verbatim: "\(view.reports)")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.white)
            .frame(minWidth: 16, minHeight: 16)
            .background(SessionStatus.done.tint, in: .capsule)
            .offset(x: 4, y: -4)
            .accessibilityIdentifier("dispatch-graph-badge")
        }
      }
      dispatcherLabel
    }
  }

  private var dispatcherLabel: some View {
    Text("派活方").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
  }

  private var footer: some View {
    HStack(spacing: 8) {
      Spacer()
      Button("拒绝") { decide(false) }
        .controlSize(.small)
      Button {
        decide(true)
      } label: {
        Text(verbatim: startTitle)
      }
      .buttonStyle(.borderedProminent)
      .controlSize(.small)
      .accessibilityIdentifier("dispatch-graph-start")
    }
  }

  /// `开始 2 个 · 接管 1 个` (169B).
  private var startTitle: String {
    if starts > 0 && adopts > 0 { return String(ui: "开始 \(starts) 个 · 接管 \(adopts) 个") }
    if adopts > 0 { return String(ui: "接管 \(adopts) 个") }
    return String(ui: "开始 \(starts) 个")
  }
}

/// The lines under the nodes: a curve from the dispatcher to each of its sessions, and a bend down from a session to
/// each session it dispatched. Drawn once per layout; the dots on them stand still.
private struct DispatchLines: View {
  let nodes: [DispatchNode]
  let frames: [String: CGRect]

  var body: some View {
    Canvas { context, _ in
      guard let root = frames[DispatchGraphCard.root] else { return }
      let start = CGPoint(x: root.maxX, y: root.midY)
      for node in nodes {
        guard let box = frames[node.id] else { continue }
        let end = CGPoint(x: box.minX, y: box.midY)
        let bend = (start.x + end.x) / 2
        let (c1, c2) = (CGPoint(x: bend, y: start.y), CGPoint(x: bend, y: end.y))
        var path = Path()
        path.move(to: start)
        path.addCurve(to: end, control1: c1, control2: c2)
        let look = LineLook(node.state)
        context.stroke(path, with: .color(look.color), style: look.style)
        for (t, radius, opacity) in look.dots {
          let p = Self.point(start, c1, c2, end, t)
          context.fill(
            Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)),
            with: .color(look.dot.opacity(opacity)))
        }
        for child in node.children {
          guard let small = frames[child.id] else { continue }
          let x = box.midX
          let y = small.midY
          var bendPath = Path()
          bendPath.move(to: CGPoint(x: x, y: box.maxY))
          bendPath.addLine(to: CGPoint(x: x, y: y - 12))
          bendPath.addQuadCurve(to: CGPoint(x: x + 12, y: y), control: CGPoint(x: x, y: y))
          bendPath.addLine(to: CGPoint(x: small.minX, y: y))
          let childLook = LineLook(child.state)
          context.stroke(bendPath, with: .color(childLook.color), style: childLook.style)
          if child.state == .working {
            context.fill(
              // Halfway down the vertical run, wherever the rows put it.
              Path(ellipseIn: CGRect(x: x - 2.5, y: (box.maxY + y - 12) / 2 - 2.5, width: 5, height: 5)),
              with: .color(childLook.dot))
          }
        }
      }
    }
  }

  /// The cubic Bézier's point at `t`.
  private static func point(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, _ t: CGFloat) -> CGPoint {
    let u = 1 - t
    let a = u * u * u
    let b = 3 * u * u * t
    let c = 3 * u * t * t
    let d = t * t * t
    return CGPoint(
      x: a * p0.x + b * p1.x + c * p2.x + d * p3.x, y: a * p0.y + b * p1.y + c * p2.y + d * p3.y)
  }
}

/// How a line to a node is drawn, from the node's state (169): dashed grey while it waits for 开始, dashed with two
/// dots while it works, solid while it waits on you or failed, faint with one dot once done.
private struct LineLook {
  var color: Color
  var style: StrokeStyle
  var dot: Color
  /// Where on the curve (0–1), how big, how strong.
  var dots: [(CGFloat, CGFloat, Double)]

  init(_ state: DispatchNode.State) {
    let tint = DispatchWords.glyph(state).tint
    dot = tint
    dots = []
    switch state {
    case .pending:
      color = Color.secondary.opacity(0.6)
      style = StrokeStyle(lineWidth: 1.25, lineCap: .round, dash: [3, 4])
    case .working:
      color = tint
      style = StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 4])
      dots = [(0.42, 3, 1), (0.62, 2.5, 0.45)]
    case .attention, .error:
      color = tint
      style = StrokeStyle(lineWidth: 1.5, lineCap: .round)
    case .done:
      color = tint.opacity(0.55)
      style = StrokeStyle(lineWidth: 1.5, lineCap: .round)
      dots = [(0.55, 3.5, 1)]
    case .exited:
      color = Color(nsColor: .tertiaryLabelColor)
      style = StrokeStyle(lineWidth: 1, lineCap: .round)
    }
  }
}

/// A session's round node: its agent's mark in a ring of its status — a dashed ring waiting for 开始, an open arc
/// working, a ring with a glow waiting on you or failed, a full ring done.
private struct NodeCircle: View {
  let state: DispatchNode.State
  let agent: CliAgent?
  let size: CGFloat

  var body: some View {
    let tint = DispatchWords.glyph(state).tint
    ZStack {
      if state == .attention || state == .error { Circle().fill(tint.opacity(0.14)).padding(-6) }
      Circle().fill(Color.primary.opacity(0.05))
      switch state {
      case .pending:
        Circle().strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
      case .working:
        Circle().strokeBorder(tint.opacity(0.22), lineWidth: 1.5)
        Circle().inset(by: 0.875).trim(from: 0, to: 0.72)
          .stroke(tint, style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
          .rotationEffect(.degrees(-90))
      default:
        Circle().strokeBorder(tint, lineWidth: 1.5)
      }
      if let agent { AgentMark(agent: AgentMarkKind(.agent(agent)), size: (size * 0.46).rounded()) }
    }
    .frame(width: size, height: size)
  }
}

/// A session in the graph: its node, then its title and agent, its changes and clock, and its state (with what it
/// does now) — two lines for a session a child dispatched. Clicking it opens the session.
private struct NodeRow: View {
  let node: DispatchNode
  /// 36 for the dispatcher's own sessions, 28 for theirs.
  let size: CGFloat
  let adoptedSince: Double?
  let now: Double
  @Environment(\.openSession) private var openSession

  private var opens: Bool { node.state != .pending && !node.gone && node.declined == nil }
  private var top: Bool { size > 30 }

  var body: some View {
    HStack(alignment: .center, spacing: top ? 14 : 12) {
      // A request to take over a session that runs already shows it running.
      NodeCircle(
        state: node.state == .pending && adoptedSince != nil ? .working : node.state, agent: node.agent, size: size
      )
      .anchorPreference(key: NodeAnchors.self, value: .bounds) { [node.id: $0] }
      VStack(alignment: .leading, spacing: 4) { lines }
        .font(.system(size: 12))
        .lineLimit(1)
    }
    .contentShape(.rect)
    .onTapGesture { open() }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("dispatch-node")
    .accessibilityValue(Text(verbatim: node.state.rawValue))
    .accessibilityAction(named: Text("打开")) { open() }
  }

  private func open() {
    if opens { openSession?(node.id) }
  }

  private var who: String {
    [node.agent?.spec.label ?? "", node.model ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
  }

  @ViewBuilder private var lines: some View {
    HStack(spacing: 8) {
      Text(verbatim: node.gone ? String(ui: "已不在工作区的会话") : node.title)
        .font(.system(size: 13, weight: .medium))
        .truncationMode(.tail)
      if node.state == .pending {
        Text(adoptedSince != nil ? LocalizedStringKey("接管") : LocalizedStringKey("新开")).font(.system(size: 11))
          .foregroundStyle(.tertiary)
      } else if !who.isEmpty && node.declined == nil {
        Text(verbatim: who).foregroundStyle(.secondary)
      }
    }
    if node.state == .pending {
      if let adoptedSince {
        Text("\(node.agent?.spec.label ?? "") · 已在运行 \(DispatchWords.elapsed(now - adoptedSince))")
          .foregroundStyle(.secondary)
      } else if !who.isEmpty {
        Text(verbatim: who).foregroundStyle(.secondary)
      }
    } else if let declined = node.declined {
      Text(declined == .declined ? LocalizedStringKey("你拒绝了") : LocalizedStringKey("没有回答，没开"))
        .foregroundStyle(.secondary)
    } else if !node.gone {
      let time = DispatchWords.time(node, now: now)
      if top {
        if node.changes != nil || time != nil {
          HStack(spacing: 6) {
            if let changes = node.changes { DispatchWords.changes(changes) }
            if let time { Text(verbatim: time).foregroundStyle(.tertiary) }
          }
        }
        stateRow
      } else {
        HStack(spacing: 6) {
          stateRow
          if let time { Text(verbatim: time).foregroundStyle(.tertiary) }
        }
      }
    }
  }

  /// The state, in its status colour while it needs you, with 去处理 while it waits on you.
  private var stateRow: some View {
    let urgent = node.state == .attention || node.state == .error
    return HStack(spacing: 8) {
      stateText
        .foregroundStyle(urgent ? AnyShapeStyle(DispatchWords.glyph(node.state).tint) : AnyShapeStyle(.secondary))
        .truncationMode(.middle)
      if node.state == .attention {
        Button("去处理") { openSession?(node.id) }
          .buttonStyle(.borderedProminent)
          .controlSize(.mini)
      }
    }
  }

  /// `运行中 · 编辑 server/auth/refresh.ts`, `等你确认：运行 pnpm lint`, `已完成 · 报告已送回`.
  private var stateText: Text {
    let word = DispatchWords.state(node.state)
    switch node.state {
    case .working: return Text(verbatim: node.action.map { "\(word) · \($0)" } ?? word)
    case .attention: return Text(verbatim: node.action ?? word)
    case .done where node.reported: return Text(verbatim: "\(word) \(String(ui: "· 报告已送回"))")
    default: return Text(verbatim: word)
    }
  }
}

/// The graph where `wavi run` was called, drawn from the hub and the status store. In a chat kept off screen
/// (`hold`), run there it draws what it drew then and stops following them; `wakes` brings it back once shown.
struct GuiDispatchGraph: View {
  let ids: [String]
  let chat: ChatSession
  var hold: ChatHold? = nil
  var wakes = 0
  @Environment(DispatchHub.self) private var hub
  @Environment(WorkspaceStore.self) private var store
  @Environment(StatusStore.self) private var status
  /// What it drew when it first ran off screen. Made once on screen (a class instance as `@State`'s initial value
  /// would run this view again every time the transcript does).
  @State private var still: Still?

  private final class Still {
    var view: DispatchView?
  }

  /// The graph as the hub has it, or off screen as it was the first time it ran there.
  private func drawn() -> DispatchView {
    if let hold, hold.off, let view = still?.view { return view }
    let view = hub.dispatchView(ids: ids, facts: chat.dispatchFacts, status: status)
    // Observed: each node's live status redraws the graph.
    let _ = view.nodes.flatMap { [$0] + $0.children }.map { status.live($0.id).glyph }
    let _ = hub.childChanges.count
    if let hold, hold.off {
      still?.view = view
      hold.ran = true
    } else {
      still?.view = nil
    }
    return view
  }

  var body: some View {
    let view = drawn()
    TimelineView(.periodic(from: .now, by: 30)) { context in
      DispatchGraphCard(
        model: DispatchGraphModel(
          view: view, dispatcherAgent: store.session(chat.owner)?.kind.agent, base: base(view),
          adoptedSince: adopted(view), now: context.date.timeIntervalSince1970 * 1000)
      ) { go in
        hub.decide(parent: chat.owner, go: go)
      }
    }
    .onAppear { if still == nil { still = Still() } }
  }

  private func base(_ view: DispatchView) -> String? {
    if case .start(_, let base, _, let plan)? = view.waiting.first(where: { !$0.isAdopt }) {
      return plan.item.base == WaviBase.snapshot.rawValue ? String(ui: "当前改动的快照") : String(ui: "基于 \(base)")
    }
    return nil
  }

  private func adopted(_ view: DispatchView) -> [String: Double] {
    var out: [String: Double] = [:]
    for case .adopt(let ids, _, _, _, _) in view.waiting {
      if let session = store.session(ids.childId) { out[ids.childId] = session.startedAt }
    }
    return out
  }
}

// MARK: - Wavi's messages (148G notice, 148H report)

struct WaviMessageView: View {
  let message: WaviMessage
  let at: Double

  var body: some View {
    switch message {
    case .notice(let notice):
      NoticeLine(notice: notice)
    case .report(let reports):
      VStack(alignment: .leading, spacing: 8) {
        ForEach(reports, id: \.childId) { ReportCard(report: $0, at: at) }
      }
    }
  }
}

private struct NoticeLine: View {
  let notice: ParsedNotice

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "person.fill").font(.system(size: 10))
      Text(verbatim: text).lineLimit(1).truncationMode(.tail)
    }
    .font(.system(size: 12))
    .foregroundStyle(.tertiary)
    .accessibilityIdentifier("dispatch-notice")
  }

  private var text: String {
    let n = notice.ids.count
    switch notice.outcome {
    case .started:
      return String(ui: "已开始 \(n) 个会话：\(notice.titles.joined(separator: String(ui: "、")))")
    case .declined: return String(ui: "你拒绝了 \(n) 个会话")
    case .timeout: return String(ui: "\(DispatchLimits.confirmMs / 60000) 分钟没有回答，没有开 \(n) 个会话")
    }
  }
}

private struct ReportCard: View {
  let report: ParsedReport
  let at: Double
  @Environment(\.openSession) private var openSession

  private var agent: CliAgent? { CliAgent.allCases.first { $0.spec.label == report.agent } }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        if let agent { AgentMark(agent: AgentMarkKind(.agent(agent)), size: 14) }
        Text("报告").foregroundStyle(.secondary)
        Text(verbatim: report.title).fontWeight(.semibold).lineLimit(1)
        if let event = report.event {
          StatusGlyph(status: glyph(event), size: 11)
          Text(verbatim: word(event)).foregroundStyle(.secondary).font(.system(size: 12))
        }
        Spacer(minLength: 8)
        if at > 0 { Text(verbatim: ChatTime.clock(at)).font(.system(size: 11)).foregroundStyle(.tertiary) }
      }
      if !facts.isEmpty {
        DispatchWords.changes(facts).font(.system(size: 12)).lineLimit(1)
      }
      if !report.excerpt.isEmpty {
        Text(verbatim: report.excerpt).lineLimit(6).fixedSize(horizontal: false, vertical: true)
      }
      Button {
        openSession?(report.childId)
      } label: {
        HStack(spacing: 2) {
          Text("打开会话")
          Image(systemName: "chevron.right").font(.system(size: 9))
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
      }
      .buttonStyle(.stateQuiet)
    }
    .font(.system(size: 13))
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(nsColor: ChatCard.fill), in: .rect(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: ChatCard.edge), lineWidth: 1))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("dispatch-report")
  }

  private var facts: String { report.facts.joined(separator: " · ") }

  private func glyph(_ event: ChildReport.Event) -> SessionStatus {
    switch event {
    case .report, .done: .done
    case .error: .error
    case .exited: .exited
    }
  }

  private func word(_ event: ChildReport.Event) -> String {
    switch event {
    case .report: String(ui: "发来报告")
    case .done: String(ui: "一轮结束")
    case .error: String(ui: "出错")
    case .exited: String(ui: "agent 已退出")
    }
  }
}

// MARK: - The members strip (148H folded, 148I open)

struct DispatchCrewStrip: View {
  let view: DispatchView
  let now: Double
  @Binding var open: Bool
  var showGraph: (() -> Void)?
  @Environment(\.openSession) private var openSession

  private var all: [DispatchNode] { view.nodes.flatMap { [$0] + $0.children } }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      head
      if open {
        ForEach(all, id: \.id) { row($0) }
      }
    }
    .font(.system(size: 13))
    .padding(.horizontal, 12)
    .padding(.vertical, open ? 6 : 0)
    .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: ChatCard.edge), lineWidth: 1))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("dispatch-crew")
  }

  private var head: some View {
    HStack(spacing: 8) {
      avatars
      Text(verbatim: headText).fontWeight(.medium).lineLimit(1)
      if !open, let urgent = view.urgent {
        Text(verbatim: "·").foregroundStyle(.tertiary)
        StatusGlyph(status: DispatchWords.glyph(urgent.state), size: 11)
        Text(verbatim: "\(urgent.title) \(urgent.action ?? DispatchWords.state(urgent.state))")
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.tail)
      } else if !open, view.settled, view.reports > 0 {
        Text(verbatim: "·").foregroundStyle(.tertiary)
        Text("\(view.reports) 份报告").foregroundStyle(.secondary)
      }
      Spacer(minLength: 8)
      if !open, let urgent = view.urgent {
        actionButton(urgent)
      }
      if open, let showGraph {
        Button("看图", action: showGraph).controlSize(.small)
      }
      Button {
        open.toggle()
      } label: {
        Image(systemName: open ? "chevron.down" : "chevron.right")
          .font(.system(size: 11))
          .frame(width: 16, height: 16)
          .contentShape(.rect)
      }
      .buttonStyle(.stateIcon)
      .foregroundStyle(.secondary)
      .accessibilityLabel(open ? Text("收起") : Text("展开"))
    }
    .frame(height: 36)
  }

  private var headText: String {
    if view.settled {
      return all.count == 1 ? String(ui: "会话已结束") : String(ui: "\(all.count) 个会话都结束了")
    }
    return String(ui: "派出 \(view.nodes.count) 个会话")
  }

  /// Up to six agent marks, each ringed by its session's state colour.
  private var avatars: some View {
    HStack(spacing: -4) {
      ForEach(Array(all.prefix(6)), id: \.id) { node in
        Group {
          if let agent = node.agent {
            AgentMark(agent: AgentMarkKind(.agent(agent)), size: 12)
          } else {
            Image(systemName: "questionmark").font(.system(size: 9))
          }
        }
        .frame(width: 20, height: 20)
        .background(Color(nsColor: .textBackgroundColor), in: .circle)
        .overlay(Circle().strokeBorder(DispatchWords.glyph(node.state).tint, lineWidth: 1.5))
      }
    }
  }

  private func row(_ node: DispatchNode) -> some View {
    HStack(spacing: 8) {
      StatusGlyph(status: DispatchWords.glyph(node.state), size: 11)
      if let agent = node.agent { AgentMark(agent: AgentMarkKind(.agent(agent)), size: 13) }
      Text(verbatim: node.title).lineLimit(1)
      Text(verbatim: line(node)).foregroundStyle(.secondary).font(.system(size: 12)).lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: 8)
      if let time = DispatchWords.time(node, now: now) {
        Text(verbatim: time).foregroundStyle(.tertiary).font(.system(size: 11))
      }
      actionButton(node)
    }
    .frame(height: 32)
  }

  private func line(_ node: DispatchNode) -> String {
    if node.state == .working || node.state == .attention, let action = node.action { return action }
    if node.state == .done, let changes = node.changes {
      return DispatchWords.state(node.state) + " · " + (changes.components(separatedBy: " · ").last ?? changes)
    }
    return DispatchWords.state(node.state)
  }

  @ViewBuilder private func actionButton(_ node: DispatchNode) -> some View {
    if node.state == .attention {
      Button("去处理") { openSession?(node.id) }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
    } else if !node.gone, node.declined == nil, node.state != .pending {
      Button("打开") { openSession?(node.id) }
        .controlSize(.small)
    }
  }
}

/// Over a GUI dispatcher's composer: the members strip while its dispatch is under way (and after, until its next
/// message), the requests no graph draws, an agent's 定时任务 to start, then what waits for 送进去.
struct GuiDispatchBars: View {
  let session: String
  let agent: AgentMarkKind
  let chat: ChatSession
  /// In a chat kept off screen (`hold`), run there it draws what it drew then and stops following the hub and every
  /// session's status; `wakes` brings it back once shown. Neither changes when the chat only leaves or comes back.
  var hold: ChatHold? = nil
  var wakes = 0
  @Environment(DispatchHub.self) private var hub
  @Environment(StatusStore.self) private var status
  @State private var open = false
  /// What it drew when it first ran off screen. Made once on screen (a class instance as `@State`'s initial value
  /// would run this view again every time the chat does).
  @State private var still: Still?

  private final class Still {
    var drawn: (view: DispatchView, undrawn: Set<String>)?
  }

  /// The members and requests as the hub has them, or off screen as they were the first time it ran there.
  private func drawn() -> (view: DispatchView, undrawn: Set<String>) {
    if let hold, hold.off, let drawn = still?.drawn { return drawn }
    let ids = DispatchGui.childIds(session, sessions: hub.dispatchChildren(status), confirms: hub.confirms)
    let view = hub.dispatchView(ids: ids, facts: chat.dispatchFacts, status: status)
    let _ = view.nodes.flatMap { [$0] + $0.children }.map { status.live($0.id).glyph }
    let undrawn = Set(
      DispatchGui.undrawnWaiting(session, confirms: hub.confirms, drawn: chat.dispatchFacts.drawn).map(\.callId))
    if let hold, hold.off {
      still?.drawn = (view, undrawn)
      hold.ran = true
    } else {
      still?.drawn = nil
    }
    return (view, undrawn)
  }

  var body: some View {
    #if DEBUG
      let _ = SwitchCounts.note(.dispatchBars)
    #endif
    let (view, undrawn) = drawn()
    VStack(spacing: 8) {
      if view.waiting.count < view.nodes.count, DispatchGui.stripShown(view, lastUserAt: chat.dispatchFacts.lastUserAt)
      {
        TimelineView(.periodic(from: .now, by: 30)) { context in
          DispatchCrewStrip(view: view, now: context.date.timeIntervalSince1970 * 1000, open: $open)
        }
      }
      if !undrawn.isEmpty { DispatchConfirmBar(session: session, agent: agent, only: undrawn) }
      ScheduleConfirmBar(session: session)
      HeldMessagesBar(session: session, titles: false)
    }
    .onAppear { if still == nil { still = Still() } }
  }
}
