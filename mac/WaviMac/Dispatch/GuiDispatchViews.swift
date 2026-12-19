// A GUI dispatcher's dispatch in its chat (PRD F21, Figma 148F–I; src/renderer/gui/Dispatch.tsx): the turn's `wavi run`
// calls as one fan-out graph — the dispatcher on the left, a card per session it named on the right, asking for 拒绝 /
// 开始 while they wait (148F), alive once they run (148G) —, Wavi's notice of what started as a quiet line, a child's
// report as a card (148H), and over the composer a members strip, folded to one line with what needs you (148H) or
// open to a row per session (148I), then the reports that wait for 送进去. The graph and the strip read one view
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

// MARK: - The graph (148F / 148G)

/// What the graph draws besides the view: who dispatched, from where, and the requests' kinds.
struct DispatchGraphModel {
  var view: DispatchView
  var dispatcherTitle: String
  var dispatcherGlyph: SessionStatus
  /// `基于 main`, or `当前改动的快照`.
  var base: String?
  /// A `wavi adopt` request's session, by id: since when it has run (148F 已在运行 4 分钟).
  var adoptedSince: [String: Double] = [:]
  var now: Double
}

struct DispatchGraphCard: View {
  let model: DispatchGraphModel
  var decide: (Bool) -> Void = { _ in }

  private var view: DispatchView { model.view }
  private var waiting: Bool { !view.waiting.isEmpty }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      header
      HStack(alignment: .center, spacing: 0) {
        dispatcherPill
          .frame(width: 180, alignment: .leading)
        connectors
          .frame(width: 44)
        VStack(spacing: 12) {
          ForEach(view.nodes, id: \.id) { node in
            NodeCard(node: node, adoptedSince: model.adoptedSince[node.id], now: model.now)
          }
        }
        .frame(maxWidth: .infinity)
      }
      .coordinateSpace(name: "graph")
      if waiting { footer }
    }
    .font(.system(size: 13))
    .padding(14)
    .background(Color(nsColor: ChatCard.fill), in: .rect(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: ChatCard.edge), lineWidth: 1))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("dispatch-graph")
  }

  private var starts: Int { view.waiting.filter { !$0.isAdopt }.count }
  private var adopts: Int { view.waiting.filter(\.isAdopt).count }

  private var headText: String {
    if waiting { return Dispatch.graphHead(starts: starts, adopts: adopts, lang: AppLang.lang) }
    let all = view.nodes
    if !all.isEmpty, all.allSatisfy({ $0.declined != nil }) { return String(ui: "没有开 \(all.count) 个会话") }
    return String(ui: "派出 \(all.count) 个会话")
  }

  private var header: some View {
    HStack(spacing: 8) {
      Image(systemName: "person.fill").font(.system(size: 11)).foregroundStyle(.secondary)
      Text(verbatim: headText).fontWeight(.semibold).lineLimit(1)
      if let base = model.base { Text(verbatim: base).foregroundStyle(.tertiary).font(.system(size: 12)).lineLimit(1) }
      Spacer(minLength: 8)
      if !waiting, let counts = countsText {
        Text(verbatim: counts).foregroundStyle(.secondary).font(.system(size: 12)).lineLimit(1)
      }
    }
  }

  /// `1 等你 · 1 运行中 · 1 完成 · 6 分钟`.
  private var countsText: String? {
    let c = view.counts
    var parts: [String] = []
    if let n = c[.attention], n > 0 { parts.append(String(ui: "\(n) 等你")) }
    if let n = c[.error], n > 0 { parts.append(String(ui: "\(n) 出错")) }
    if let n = c[.working], n > 0 { parts.append(String(ui: "\(n) 运行中")) }
    if let n = c[.done], n > 0 { parts.append(String(ui: "\(n) 完成")) }
    let starts = view.nodes.compactMap(\.since)
    if let first = starts.min() { parts.append(DispatchWords.elapsed((view.settledAt ?? model.now) - first)) }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  private var dispatcherPill: some View {
    HStack(spacing: 6) {
      StatusGlyph(status: model.dispatcherGlyph, size: 12)
      Text(verbatim: model.dispatcherTitle).lineLimit(1).truncationMode(.tail)
    }
    .padding(.horizontal, 10)
    .frame(height: 32)
    .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: ChatCard.edge), lineWidth: 1))
    .overlay(alignment: .topTrailing) {
      if view.reports > 0 {
        Text(verbatim: "\(view.reports)")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(.white)
          .frame(minWidth: 16, minHeight: 16)
          .background(Color.accentColor, in: .capsule)
          .offset(x: 6, y: -6)
          .accessibilityIdentifier("dispatch-graph-badge")
      }
    }
  }

  /// From the dispatcher's right edge to each card's left edge: dashed while they wait for 开始.
  private var connectors: some View {
    GeometryReader { geo in
      let count = view.nodes.count
      let rowHeight = count > 0 ? (geo.size.height + 12) / CGFloat(count) : 0
      Path { path in
        let midY = geo.size.height / 2
        let midX = geo.size.width / 2
        path.move(to: CGPoint(x: 0, y: midY))
        path.addLine(to: CGPoint(x: midX, y: midY))
        guard count > 0 else { return }
        let first = rowHeight / 2 - 6
        let last = geo.size.height - rowHeight / 2 + 6
        path.move(to: CGPoint(x: midX, y: min(first, midY)))
        path.addLine(to: CGPoint(x: midX, y: max(last, midY)))
        for i in 0..<count {
          let y = CGFloat(i) * rowHeight + rowHeight / 2 - 6
          path.move(to: CGPoint(x: midX, y: y))
          path.addLine(to: CGPoint(x: geo.size.width, y: y))
        }
      }
      .stroke(
        Color(nsColor: ChatCard.edge),
        style: StrokeStyle(lineWidth: 1, dash: waiting ? [3, 3] : []))
    }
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

  /// `开始 2 个 · 接管 1 个` (148F).
  private var startTitle: String {
    if starts > 0 && adopts > 0 { return String(ui: "开始 \(starts) 个 · 接管 \(adopts) 个") }
    if adopts > 0 { return String(ui: "接管 \(adopts) 个") }
    return String(ui: "开始 \(starts) 个")
  }
}

private struct NodeCard: View {
  let node: DispatchNode
  let adoptedSince: Double?
  let now: Double
  @Environment(\.openSession) private var openSession

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        if node.state == .pending {
          if let agent = node.agent { AgentMark(agent: AgentMarkKind(.agent(agent)), size: 14) }
        } else {
          StatusGlyph(status: DispatchWords.glyph(node.state), size: 12)
        }
        Text(verbatim: node.gone ? String(ui: "已不在工作区的会话") : node.title)
          .fontWeight(.medium)
          .lineLimit(1)
          .truncationMode(.tail)
        Spacer(minLength: 8)
        trailing
      }
      second
        .font(.system(size: 12))
        .lineLimit(1)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
    .overlay(
      RoundedRectangle(cornerRadius: 8).strokeBorder(
        node.state == .pending ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color(nsColor: ChatCard.edge)),
        style: StrokeStyle(lineWidth: 1, dash: node.state == .pending ? [3, 3] : []))
    )
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("dispatch-node")
    .accessibilityValue(Text(verbatim: node.state.rawValue))
  }

  @ViewBuilder private var trailing: some View {
    if node.state == .pending {
      Text(adoptedSince != nil ? LocalizedStringKey("接管") : LocalizedStringKey("新开")).font(.system(size: 11))
        .foregroundStyle(.secondary)
    } else if node.state == .attention {
      Button("去处理") { openSession?(node.id) }
        .buttonStyle(.borderedProminent)
        .controlSize(.mini)
    } else if !node.gone && node.declined == nil {
      Button("打开") { openSession?(node.id) }
        .controlSize(.mini)
    }
  }

  @ViewBuilder private var second: some View {
    let label = node.agent?.spec.label ?? ""
    if node.state == .pending {
      if let adoptedSince {
        Text("\(label) · 已在运行 \(DispatchWords.elapsed(now - adoptedSince))").foregroundStyle(.secondary)
      } else {
        Text(verbatim: [label, node.model ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
          .foregroundStyle(.secondary)
      }
    } else if let declined = node.declined {
      Text(declined == .declined ? LocalizedStringKey("你拒绝了") : LocalizedStringKey("没有回答，没开")).foregroundStyle(
        .secondary)
    } else {
      HStack(spacing: 6) {
        if let agent = node.agent { AgentMark(agent: AgentMarkKind(.agent(agent)), size: 12) }
        if let model = node.model { Text(verbatim: model).foregroundStyle(.secondary) }
        if let changes = node.changes { DispatchWords.changes(changes) }
        if let time = DispatchWords.time(node, now: now) { Text(verbatim: time).foregroundStyle(.tertiary) }
        Text(verbatim: stateLine).foregroundStyle(.secondary)
        if node.reported && node.state == .done { Text("· 报告已送回").foregroundStyle(.tertiary) }
      }
    }
  }

  /// What it does now while it works or waits on you, else the state's word.
  private var stateLine: String {
    if node.state == .working || node.state == .attention, let action = node.action { return action }
    return DispatchWords.state(node.state)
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
          view: view, dispatcherTitle: store.session(chat.owner)?.title ?? "",
          dispatcherGlyph: status.live(chat.owner).glyph, base: base(view),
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
    let branches = view.nodes.compactMap { store.worktree(of: $0.id)?.baseBranch }
    return branches.first.map { String(ui: "基于 \($0)") }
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
