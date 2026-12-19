// The right panel's Git 图谱 (PRD F17, Figma 138H; Electron reference src/renderer/panels/git/GitView.tsx and
// GraphView.tsx): the scope pop-up, then one 26-high row per commit of the session's repository, its lanes, ref pills,
// subject and age. Rows are lazy and the next page loads 60 rows before the end; the graph reloads when the worktree's
// `.git` changes (WorktreeWatches) and checks the refs every 4 s while it shows, as the Electron app does.
import AppKit
import SwiftUI
import WaviKit

struct GitGraphView: View {
  let context: InspectorContext

  @Environment(WorktreeWatches.self) private var watches
  @Environment(GitGraphStore.self) private var store
  @State private var watch: WorktreeWatches.Token?
  @State private var cards = HoverCards()
  @State private var side = MenuAnchor.Box()
  #if DEBUG
    @Environment(StatusStore.self) private var status
    @Environment(\.inspectorActions) private var actions
  #endif

  private var root: String? { context.preview ? nil : context.worktreePath }

  var body: some View {
    let state = root.map(store.state) ?? RootGraph()
    let _ = root.map { store.prefetch($0, known: known, sessions: sessions) }
    VStack(alignment: .leading, spacing: 12) {
      GraphBar(state: state) { scope in
        if let root { store.setScope(root, scope) }
      }
      if context.preview {
        GraphList(data: GitGraphPreview.data, loadingMore: false, root: nil) { _ in }
      } else {
        content(state)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(MenuAnchor(box: side))
    .environment(cards)
    .environment(\.cardSide, side)
    // A worktree path new to the project reloads, so git resolves it (GitView.tsx reloads on `knownKey`).
    .task(id: [root ?? ""] + known) { await follow() }
    .onChange(of: context.worktrees) {
      if let root { store.setSessions(root, sessions) }
    }
    .onDisappear {
      watch?.stop()
      watch = nil
      cards.close()
    }
    #if DEBUG
      .onAppear { GitActionsCheck.attach(status: status, select: actions.select) }
    #endif
  }

  @ViewBuilder
  private func content(_ state: RootGraph) -> some View {
    switch state.graph {
    case .loading: Notice(text: "正在读取提交…")
    case .noGit: Notice(text: "未找到 git。安装 Xcode 命令行工具（xcode-select --install）或 Homebrew 的 git 后重新打开。")
    case .notRepo: Notice(text: "不是 git 仓库")
    case .failed(let error): Notice(text: "无法读取 git 历史：\(error)")
    case .loaded(let data) where data.commits.isEmpty: Notice(text: "还没有提交")
    case .loaded(let data):
      GraphList(data: data, loadingMore: state.loadingMore, root: root) { _ in
        if let root { Task { await store.loadMore(root) } }
      }
      .id(root)
    }
  }

  /// The project's worktree folders the workspace knows: its main checkout, the shown one, those with sessions.
  private var known: [String] {
    var known: [String] = []
    for path in [context.projectRoot, context.worktreePath].compactMap(\.self) + context.worktrees.map(\.path)
    where !known.contains(path) {
      known.append(path)
    }
    return known
  }

  /// Each worktree's sessions, the tab shown last first: every worktree's pill carries its sessions' status.
  private var sessions: [String: [String]] {
    Dictionary(context.worktrees.map { ($0.path, $0.sessions) }, uniquingKeysWith: { first, _ in first })
  }

  /// Loads the graph, then follows the worktree: `.git` changes and the ref check every pollMs while a window of the
  /// app is visible (Electron: while the document is visible).
  private func follow() async {
    guard let root else { return }
    watch = watches.subscribe(root) { [store] change in
      if change.git { Task { await store.checkForUpdates(root) } }
    }
    await store.load(root, known: known, sessions: sessions)
    while !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(GitGraphStore.pollMs))
      guard !Task.isCancelled else { return }
      if NSApp.occlusionState.contains(.visible) { await store.checkForUpdates(root) }
    }
  }
}

/// Figma 138H Graph Bar: the scope pop-up button (120 wide) and, after a failed 拉取, git's first line.
private struct GraphBar: View {
  let state: RootGraph
  let setScope: @MainActor (GitScope) -> Void

  var body: some View {
    HStack(spacing: 12) {
      Picker(selection: Binding(get: { state.scope }, set: { setScope($0) })) {
        ForEach(GitScope.allCases) { Text($0.title).tag($0) }
      } label: {
        EmptyView()
      }
      .pickerStyle(.menu)
      .labelsHidden()
      .frame(width: 120)
      if let error = state.fetchError {
        Text("拉取失败：\(error.components(separatedBy: "\n").first ?? "")")
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.tail)
          .help(error)
      }
      Spacer(minLength: 0)
    }
    .frame(height: 24)
  }
}

/// The graph's state when it has no rows to show.
private struct Notice: View {
  let text: LocalizedStringKey

  var body: some View {
    Text(text)
      .font(.caption)
      .foregroundStyle(.tertiary)
      .multilineTextAlignment(.center)
      .padding(24)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// The commit rows. New commits arriving above keep the rows in view where they were, unless the list is at its top.
struct GraphList: View {
  let data: GraphData
  let loadingMore: Bool
  /// The repository the cards read; nil draws none (the preview).
  let root: String?
  let loadMore: (Int) -> Void

  /// Ask for the next page this many rows before the end (GraphView.tsx PREFETCH_ROWS).
  static let prefetchRows = 60
  /// Rows the text column is aligned to before the list reports which rows show (more than a tall panel holds).
  static let firstScreenRows = 40

  @State private var position = ScrollPosition(idType: String.self)
  @State private var atTop = true
  @State private var placed = false
  @State private var width: CGFloat = 296
  /// Lane columns the rows in view draw in; the text column follows them (Figma 163A).
  @State private var visibleColumns: Int?

  var body: some View {
    let columns = visibleColumns ?? data.rows.prefix(Self.firstScreenRows).map(\.width).max() ?? 1
    let textLeft = GraphLines.textLeft(columns)
    TimelineView(.everyMinute) { timeline in
      let now = timeline.date.timeIntervalSince1970
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(data.commits, id: \.hash) { commit in
            let i = data.index[commit.hash] ?? 0
            CommitRow(
              commit: commit, row: data.rows[i], textLeft: max(textLeft, GraphLines.textLeft(data.rows[i].width)),
              width: width,
              pills: data.pills[commit.hash] ?? [], worktrees: data.worktrees,
              age: GraphAge.text(now - Double(commit.time)), root: root
            )
            .onAppear {
              if data.hasMore && i >= data.commits.count - Self.prefetchRows { loadMore(i) }
            }
          }
          if loadingMore {
            Text("正在读取更多提交…")
              .font(.caption)
              .foregroundStyle(.tertiary)
              .frame(maxWidth: .infinity)
              .padding(.vertical, 8)
          }
        }
        .scrollTargetLayout()
        .animation(.easeOut(duration: 0.2), value: textLeft)
      }
      .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.01) { hashes in
        let widths = hashes.compactMap { data.index[$0].map { data.rows[$0].width } }
        visibleColumns = widths.max()
      }
      .scrollPosition($position, anchor: .top)
      .scrollIndicators(.automatic)
      .onScrollGeometryChange(for: Bool.self) {
        $0.contentOffset.y <= 0
      } action: { _, top in
        atTop = top
      }
      .onScrollGeometryChange(for: CGFloat.self) {
        $0.containerSize.width
      } action: { _, new in
        width = new
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text("提交"))
    .onChange(of: data.commits.first?.hash) {
      if atTop { position.scrollTo(edge: .top) }
    }
    .onAppear(perform: bringHeadIntoView)
  }

  /// First paint of a repo: the worktree's HEAD comes into view when it is further down (GraphView.tsx).
  private func bringHeadIntoView() {
    guard !placed else { return }
    placed = true
    guard let head = data.head, let index = data.index[head], index > 12 else { return }
    position.scrollTo(id: data.commits[max(0, index - 4)].hash, anchor: .top)
  }
}

/// One commit (Figma 138H Commit Row): lanes, ref pills, the subject and the age, 6 apart.
private struct CommitRow: View {
  let commit: GitCommit
  let row: GraphRow
  let textLeft: CGFloat
  /// The list's width; the pills take at most half of the text's (GitView.module.css `.pills`).
  let width: CGFloat
  let pills: [GraphPill]
  /// The repository's worktrees: a branch checked out in one opens the worktree's card.
  let worktrees: [GitWorktreeEntry]
  let age: String
  let root: String?

  @Environment(StatusStore.self) private var status
  @Environment(WorkspaceStore.self) private var store
  @Environment(WorktreeServices.self) private var services
  @Environment(\.inspectorActions) private var actions
  @Environment(HoverCards.self) private var cards
  @Environment(\.cardSide) private var side
  @State private var anchor = MenuAnchor.Box()
  /// The pointer is on the row (a pill counts): leaving a pill goes back to the commit's card only then.
  @State private var rowHovered = false

  var body: some View {
    HStack(spacing: 6) {
      if !pills.isEmpty {
        // The cap is the layout's own: a frame(maxWidth:) around it took the whole half and left a gap before the
        // subject (138H: 6 between the last pill and the subject).
        PillsLayout(spacing: 6, maxWidth: max(0, (width - textLeft) / 2)) {
          ForEach(pills, id: \.self) { pill in
            RefPill(pill: pill)
              .onHover { inside in
                // A worktree's or a local branch's pill shows its card in place of the commit's (GraphView.tsx).
                guard let root, let key = GraphPill.cardKey(pill, worktrees: worktrees) else { return }
                if inside {
                  cards.enter(key, anchor: anchor.view, side: side?.view) { pillCard(key, pill: pill, root: root) }
                } else if rowHovered {
                  hoverCommit(true)
                } else {
                  cards.leave()
                }
              }
          }
        }
        .layoutPriority(1)
      }
      Text(verbatim: commit.subject)
        .font(.body)
        // A merge's subject steps back so the branch's own commits read first (Figma 163A).
        .foregroundStyle(GraphLines.isMerge(row) ? .secondary : .primary)
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
      Text(verbatim: age)
        .font(.system(size: 10))
        .foregroundStyle(.tertiary)
        .lineLimit(1)
        .fixedSize()
    }
    .padding(.leading, textLeft)
    .frame(height: GraphLines.rowHeight)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(alignment: .topLeading) {
      GraphLanes(row: row, width: max(0, textLeft - 4))
    }
    .background(MenuAnchor(box: anchor))
    .contentShape(.rect)
    .onHover { inside in
      rowHovered = inside
      hoverCommit(inside)
    }
    .onDisappear { cards.close("commit:\(commit.hash)") }
    .contextMenu {
      ForEach(GraphMenu.items(pills: pills, status: status)) { item in
        Button(item.title) { GraphMenu.perform(item.action, commit: commit, select: actions.select) }
      }
    }
    .accessibilityElement(children: .combine)
  }

  /// A pill's card: the worktree's (read from git's listing of that worktree) or the branch's.
  private func pillCard(_ key: String, pill: GraphPill, root: String) -> AnyView {
    guard key.hasPrefix("worktree:") else { return AnyView(BranchCard(branch: pill.name, root: root)) }
    return AnyView(
      GraphWorktreeCard(
        root: root, path: String(key.dropFirst("worktree:".count)), store: store, status: status, services: services,
        open: actions.select, refit: { [cards] in cards.refit() }))
  }

  private func hoverCommit(_ inside: Bool) {
    guard let root else { return }
    if inside {
      cards.enter("commit:\(commit.hash)", anchor: anchor.view, side: side?.view) { [commit] in
        AnyView(CommitCard(commit: commit, root: root))
      }
    } else {
      cards.leave()
    }
  }
}

extension EnvironmentValues {
  /// The view the right panel's cards sit beside (its leading edge).
  @Entry var cardSide: MenuAnchor.Box? = nil
}

/// Pills left to right while they fit; one that does not fit is left out whole, and a pill alone on the line
/// truncates (GraphView.tsx `Pills`). Its width is that of the pills shown.
private struct PillsLayout: Layout {
  var spacing: CGFloat
  /// The most the pills take, whatever is offered.
  var maxWidth: CGFloat = .infinity

  private func shown(_ proposal: ProposedViewSize, _ subviews: Subviews) -> (count: Int, widths: [CGFloat]) {
    let limit = min(proposal.width ?? .infinity, maxWidth)
    var widths: [CGFloat] = []
    var used: CGFloat = 0
    for subview in subviews {
      let width = subview.sizeThatFits(.unspecified).width
      let needed = widths.isEmpty ? width : used + spacing + width
      if needed > limit {
        if widths.isEmpty { widths.append(limit) }
        break
      }
      widths.append(width)
      used = needed
    }
    return (widths.count, widths)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let (count, widths) = shown(proposal, subviews)
    let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
    let width = widths.reduce(0, +) + spacing * CGFloat(max(0, count - 1))
    return CGSize(width: width, height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let (count, widths) = shown(proposal, subviews)
    var x = bounds.minX
    for (i, subview) in subviews.enumerated() {
      if i < count {
        subview.place(
          at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
          proposal: ProposedViewSize(width: widths[i], height: bounds.height))
        x += widths[i] + spacing
      } else {
        subview.place(at: CGPoint(x: bounds.maxX + 10_000, y: bounds.midY), anchor: .leading, proposal: .zero)
      }
    }
  }
}

/// Figma 138H Ref: 15 high, radius 6, quinary fill, 10 pt; a worktree's pill leads with its most urgent session's
/// status glyph (a shape per status, named for VoiceOver) and names its branch in primary text, a branch is in
/// secondary text, a tag in tertiary. A worktree pill is a button that shows that session, the panel kept open
/// (GraphView.tsx `RefPill`).
private struct RefPill: View {
  let pill: GraphPill
  @Environment(StatusStore.self) private var status
  @Environment(\.inspectorActions) private var actions

  var body: some View {
    if let session = pill.urgentSession(status) {
      Button {
        actions.select(session)
      } label: {
        label(glyph: status.live(session).glyph)
      }
      .buttonStyle(.stateChip)
      .help(Text("切换到 \(pill.name) 的会话"))
      .accessibilityLabel(Text("切换到 \(pill.name) 的会话"))
    } else {
      label(glyph: pill.previewStatus.map { $0 == .running ? .running : .waiting })
        .help(Text(verbatim: pill.name))
    }
  }

  private func label(glyph: SessionStatus?) -> some View {
    HStack(spacing: 4) {
      if let glyph {
        StatusGlyph(status: glyph, size: 9.75)
          .frame(width: 12, height: 12)
      }
      Text(verbatim: pill.name)
        .font(.system(size: 10))
        .foregroundStyle(style)
        .lineLimit(1)
        .truncationMode(.middle)
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 1)
    .frame(height: 15)
    .background(.quinary, in: .rect(cornerRadius: 6))
    .contentShape(.rect(cornerRadius: 6))
  }

  private var style: HierarchicalShapeStyle {
    switch pill.kind {
    case .worktree: .primary
    case .local, .remote: .secondary
    case .tag: .tertiary
    }
  }
}

extension GraphPill {
  /// A worktree pill's most urgent session by live status (session-status.ts `compareByUrgency`); between equals the
  /// tab shown last, where Electron takes the latest activity.
  @MainActor
  func urgentSession(_ status: StatusStore) -> String? {
    let order = SessionStatus.boardOrder
    func rank(_ id: String) -> Int { order.firstIndex(of: status.live(id).glyph) ?? order.count }
    return sessions.enumerated().min { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }?.element
  }
}

/// A commit's age as Figma 138H writes it: `2 分钟`, `5 小时`, `昨天`, `2 天`; older ones in weeks, months, years
/// (graph-model.ts `commitAge`).
@MainActor
enum GraphAge {
  static func text(_ seconds: Double) -> String {
    let s = Int(max(0, seconds))
    if s < 60 { return GraphText.cached("s\(s)") { String(ui: "\(s) 秒") } }
    if s < 3600 { return GraphText.cached("m\(s / 60)") { String(ui: "\(s / 60) 分钟") } }
    if s < 86_400 { return GraphText.cached("h\(s / 3600)") { String(ui: "\(s / 3600) 小时") } }
    let days = s / 86_400
    if days == 1 { return GraphText.cached("yesterday") { String(ui: "昨天") } }
    if days < 14 { return GraphText.cached("d\(days)") { String(ui: "\(days) 天") } }
    if days < 60 { return GraphText.cached("w\(days / 7)") { String(ui: "\(days / 7) 周") } }
    if days < 365 { return GraphText.cached("mo\(days / 30)") { String(ui: "\(days / 30) 个月") } }
    return GraphText.cached("y\(days / 365)") { String(ui: "\(days / 365) 年") }
  }
}

/// The rows' catalog texts (ages, menu titles), each looked up once per language: `String(ui:)` reads the strings
/// table from disk on every call (about 3 ms), and the first screen's rows asked for 100-odd of them in one layout.
@MainActor
enum GraphText {
  private static var lang: Lang?
  private static var texts: [String: String] = [:]

  /// The text under `key`, from `resolve` the first time in this language. Reads the language, so a row redraws when
  /// it changes, as with `String(ui:)`.
  static func cached(_ key: String, _ resolve: () -> String) -> String {
    let now = AppLang.shared.lang
    if now != lang {
      lang = now
      texts = [:]
    }
    if let text = texts[key] { return text }
    let text = resolve()
    texts[key] = text
    return text
  }
}
