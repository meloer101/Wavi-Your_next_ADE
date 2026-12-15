// The session screen's toolbar (Figma 138A): the worktree's session tabs on the leading side; on the trailing side
// 恢复后发送“继续” and the usage meter (Usage/, Figma 139J), the git split button, the four panel buttons and … (Figma
// 140E: 终端 / 模拟器, then 重命名… / 在 Finder 中显示 / 复制路径 / 移到新窗口 / 关闭会话). A secondary window has no right
// panel, so neither the panel buttons nor 终端 / 模拟器 (PRD F20 · 多窗口). Toolbar items, so the system draws the glass
// and its shadows. A tab turns into a field for its name on a double click or 重命名… (Figma 140F); + opens the agent
// menu (141J), a tab's menu has 在右侧分屏 and 移到新窗口 (141K), and a tab drags to reorder, into the panes (141L) or
// out of the window into a new one (142B). A tab another pane or window shows has a hairline outline (142A).
import SwiftUI
import WaviKit

struct SessionToolbar: ToolbarContent {
  let worktree: WorktreeState
  @Binding var selectedTab: String
  /// The shown session's agent: the meter speaks for its vendor.
  let kind: AgentKind?
  /// The shown session's live status: a change redraws 恢复后发送“继续”.
  let live: SessionLive
  @Binding var inspector: InspectorView?
  let status: StatusStore
  /// Nil while the palette, a sheet or a close confirmation is in front: the … menu's items are greyed.
  let commands: WindowCommands?
  /// The shown session's worktree folder, for 在 Finder 中显示 and 复制路径.
  let path: String?
  /// 自动领取 #N: the shown session's claimed issue (Figma 146E).
  var claimed: AutoClaimed? = nil
  /// The 定时任务 that opened the shown session (Figma 142K).
  var scheduledBy: String? = nil
  /// The right panel's buttons: only the main window has the panel.
  var panels = true
  /// The shown session leads its project: `leader · 本小时叫醒 N 次` (Figma 148C).
  var leader = false
  /// The shown session was dispatched: `由「…」派出`, a click shows its dispatcher (Figma 148E).
  var openDispatcher: ((String) -> Void)? = nil
  /// The + menu's choice: a new tab of that agent in the shown session's worktree.
  let startTab: (AgentKind) -> Void

  /// The shown agent is up and its status cannot follow its hooks (SessionHeader.tsx `agentUp && hooks === 'unavailable'`):
  /// the toolbar says the status follows the title only.
  private var hooksDegraded: Bool {
    let _ = live.glyph
    guard let kind, kind != .shell, status.hooksHealth.degraded(selectedTab) else { return false }
    let phase = status.state(selectedTab)?.phase
    return phase != nil && phase != .notStarted && phase != .exited
  }

  /// The tabs, then 自动领取 #N, the 定时任务 that opened the session and Claude's /loop, each in its own capsule
  /// (Figma 146E, 142K).
  @ToolbarContentBuilder private var leading: some ToolbarContent {
    ToolbarItem(placement: .navigation) {
      SessionTabBar(tabs: worktree.tabs, selection: $selectedTab, start: startTab)
    }
    if let claimed {
      ToolbarItem(placement: .navigation) { AutoClaimedChip(claimed: claimed) }
    }
    if let scheduledBy {
      ToolbarItem(placement: .navigation) { ScheduledByChip(name: scheduledBy) }
    }
    if status.facts.crons[selectedTab]?.isEmpty == false {
      ToolbarItem(placement: .navigation) { LoopBadge(session: selectedTab) }
    }
  }

  /// A leader's `leader · 本小时叫醒 N 次` and a child's `由「…」派出` (Figma 148C, 148E), each in its own capsule.
  @ToolbarContentBuilder private var dispatchChips: some ToolbarContent {
    if leader {
      ToolbarItem(placement: .primaryAction) { LeaderBadge(session: selectedTab) }
      ToolbarSpacer(.fixed, placement: .primaryAction)
    }
    if let openDispatcher {
      ToolbarItem(placement: .primaryAction) { DispatchedByChip(session: selectedTab, open: openDispatcher) }
      ToolbarSpacer(.fixed, placement: .primaryAction)
    }
  }

  /// The dispatch chips, the todo chip, the meter and /compact (Figma 148C, 142C, 142F): one builder item, as the body
  /// takes ten.
  @ToolbarContentBuilder private func meters(now: Double) -> some ToolbarContent {
    // Figma 147N: Ultracode is on in the shown Claude terminal (read off its screen, UltracodeMarks).
    if kind == .agent(.claude), UltracodeMarks.shared.on.contains(selectedTab) {
      ToolbarItem(placement: .primaryAction) { UltracodeBadge() }
        .sharedBackgroundVisibility(.hidden)
      ToolbarSpacer(.fixed, placement: .primaryAction)
    }
    dispatchChips
    if status.facts.todos[selectedTab]?.isEmpty == false {
      ToolbarItem(placement: .primaryAction) { TodoChip(session: selectedTab) }
      ToolbarSpacer(.fixed, placement: .primaryAction)
    }
    if UsageMeter.face(session: selectedTab, kind: kind, now: now) != nil {
      ToolbarItem(placement: .primaryAction) {
        UsageMeter(session: selectedTab, kind: kind)
      }
      ToolbarSpacer(.fixed, placement: .primaryAction)
      if CompactButton.shows(selectedTab) {
        ToolbarItem(placement: .primaryAction) { CompactButton(session: selectedTab) }
        ToolbarSpacer(.fixed, placement: .primaryAction)
      }
    }
  }

  var body: some ToolbarContent {
    leading
    ToolbarSpacer(.flexible)
    let now = Date().timeIntervalSince1970 * 1000
    let _ = live.glyph
    if UsageModel.shared.armed[selectedTab] != nil || UsageModel.shared.limitStop(selectedTab, now: now) != nil {
      ToolbarItem(placement: .primaryAction) {
        LimitResumeButton(session: selectedTab)
      }
    }
    if hooksDegraded {
      ToolbarItem(placement: .primaryAction) {
        Label("状态仅按标题判断", systemImage: "exclamationmark.circle")
          .labelStyle(.titleAndIcon)
          .font(.system(size: 13))
          .padding(.horizontal, 8)
          .help(Text("hooks 不可用，状态只能按终端标题判断"))
      }
      .sharedBackgroundVisibility(.hidden)
    }
    meters(now: now)
    ToolbarItem(placement: .primaryAction) {
      // The git split button (GitButtonView.swift): two controls in one item, so the glass is one capsule with no
      // divider (Menu's own split style draws one).
      GitSplitButton(session: selectedTab)
    }
    ToolbarSpacer(.fixed, placement: .primaryAction)
    if panels {
      ToolbarItemGroup(placement: .primaryAction) {
        ForEach([InspectorView.browser, .git, .worktree, .files]) { view in
          PanelToggle(view: view, inspector: $inspector)
        }
      }
      ToolbarSpacer(.fixed, placement: .primaryAction)
    }
    // One group, since a builder takes ten items: the paperclip (Figma 143A, the files' paths into the shown session),
    // then the worktree's `run` script (PRD F4, Figma 144D / 144E), only when its `.tr/settings.toml` has one.
    Group {
      ToolbarItem(placement: .primaryAction) { AttachFilesButton(session: selectedTab) }
      ToolbarSpacer(.fixed, placement: .primaryAction)
      if let path, ScriptRuns.shared.info(path)?.scripts.run != nil {
        ToolbarItem(placement: .primaryAction) {
          RunScriptButton(session: selectedTab) { selectedTab = $0 }
        }
      }
    }
    ToolbarItem(placement: .primaryAction) {
      Menu {
        if panels {
          ForEach([InspectorView.terminal, .simulator]) { view in
            Button {
              inspector = view
            } label: {
              Label {
                Text(view.title)
              } icon: {
                Image(systemName: view.symbol)
              }
            }
          }
          Divider()
        }
        Button("重命名…") { commands?.rename?() }
          .disabled(commands?.rename == nil)
        Button("在 Finder 中显示") {
          if let path { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        }
        .disabled(path == nil)
        Button("复制路径") {
          guard let path else { return }
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(path, forType: .string)
        }
        .disabled(path == nil)
        Button("移到新窗口") { commands?.moveToNewWindow?() }
          .disabled(commands?.moveToNewWindow == nil)
        Divider()
        Button("关闭会话") { commands?.closeSession?() }
          .keyboardShortcut("w")
          .disabled(commands?.closeSession == nil)
      } label: {
        Label("更多", systemImage: "ellipsis")
      }
      .menuIndicator(.hidden)
      .tint(inspector == .terminal || inspector == .simulator ? .accentColor : .primary)
      .foregroundStyle(.tint)
    }
  }
}

/// Opens the right panel on one view; pressing it again closes the panel. The open view's glyph is accent blue
/// (Figma 138H–M); … is tinted the same way for 终端 and 模拟器.
private struct PanelToggle: View {
  let view: InspectorView
  @Binding var inspector: InspectorView?

  var body: some View {
    Button {
      inspector = inspector == view ? nil : view
    } label: {
      Label {
        Text(view.title)
      } icon: {
        Image(systemName: view.symbol)
          .foregroundStyle(inspector == view ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
      }
    }
  }
}

/// The worktree's open sessions as tabs in one glass capsule, the selected one on the segmented control's fill, then +
/// (Figma 138A Tab Bar). Each tab's glyph is the session's live status. + opens the agent menu (141J); a tab drags
/// along the strip to reorder (a 2 pt line marks where it lands, Tabs.tsx) and off it into the panes (141L).
struct SessionTabBar: View {
  let tabs: [SessionTabState]
  @Binding var selection: String
  /// A new tab in this worktree with that agent.
  let start: (AgentKind) -> Void
  @Environment(SessionTabs.self) private var sessions
  @Environment(WorkspaceStore.self) private var store
  @Environment(PaneLayout.self) private var panes: PaneLayout?
  @Environment(AppWindows.self) private var windows: AppWindows?
  /// Each tab's place in the strip.
  @State private var frames: [String: CGRect] = [:]
  /// A tab being dragged along the strip: where it would land (an index among the tabs).
  @State private var landing: (id: String, index: Int)?

  private static let space = "tabStrip"

  var body: some View {
    let open = sessions.open(tabs)
    // Shown in another pane or window (Tabs.tsx `elsewhere`): outlined (142A).
    let elsewhere = (windows?.shownAnywhere ?? Set(panes?.shown(panes?.active()) ?? [])).subtracting([selection])
    HStack(spacing: 0) {
      ForEach(open) { tab in
        SessionTab(
          tab: tab, selected: tab.id == selection, elsewhere: elsewhere.contains(tab.id), panes: panes,
          moveOut: windows.flatMap { windows in windows.canOpen ? { windows.moveToNewWindow(tab.id) } : nil }
        ) {
          selection = tab.id
        } close: { ids in
          if let next = sessions.request(ids, selected: selection) { selection = next }
        }
        .onGeometryChange(for: CGRect.self) {
          $0.frame(in: .named(Self.space))
        } action: {
          frames[tab.id] = $0
        }
        .simultaneousGesture(
          DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .onChanged { dragged(tab.id, at: $0.location, open: open) }
            .onEnded { dropped(tab.id, at: $0.location) }
        )
      }
      newTabMenu
    }
    .padding(.horizontal, 2)
    .coordinateSpace(.named(Self.space))
    .overlay(alignment: .topLeading) {
      if let landing, let x = edge(landing.index, open: open) {
        Capsule()
          .fill(.tint)
          .frame(width: 2, height: 20)
          .offset(x: x - 1, y: 6)
          .allowsHitTesting(false)
      }
    }
  }

  /// The current tab's agent first (⌘T), the other installed agents, the ones not installed greyed, then 终端
  /// (new-session/model.ts `newTabMenu`).
  private var newTabMenu: some View {
    let current = store.isPreview ? AgentKind.agent(.claude) : (store.session(selection)?.kind ?? .shell)
    let installed = store.agents.listed
    let first: [AgentKind] = current == .shell || current.agent.map(installed.contains) == true ? [current] : []
    let others = installed.map { AgentKind.agent($0) }.filter { $0 != current }
    let missing = CliAgent.allCases.filter { !installed.contains($0) }
    return Menu {
      ForEach(first + others, id: \.self) { kind in
        let button = Button(Self.name(kind)) { start(kind) }
        if kind == current { button.keyboardShortcut("t") } else { button }
      }
      if !missing.isEmpty {
        Divider()
        ForEach(missing, id: \.self) { agent in
          Button(agent.spec.label) {}.disabled(true)
        }
      }
      if current != .shell {
        Divider()
        Button(Self.name(.shell)) { start(.shell) }
      }
    } label: {
      Image(systemName: "plus")
        .font(.system(size: 13, weight: .medium))
        .frame(width: 32, height: 32)
        .contentShape(.circle)
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .disabled(store.newTabRequest(like: selection) == nil && !store.isPreview)
    .help(Text("新建会话"))
    .accessibilityLabel(Text("新建会话"))
  }

  private static func name(_ kind: AgentKind) -> String { kind.agent?.spec.label ?? String(ui: "终端") }

  // MARK: - Dragging (Tabs.tsx, split/drag.ts)

  /// Within 12 pt of the strip a drag reorders; past that it is a session dragged into the panes.
  private func inBand(_ point: CGPoint) -> Bool {
    let height = frames.values.map(\.maxY).max() ?? 32
    return point.y >= -12 && point.y <= height + 12
  }

  private func dragged(_ id: String, at point: CGPoint, open: [SessionTabState]) {
    // Esc ended this drag: the rest of the gesture does nothing.
    if panes?.isCancelled(id) == true {
      landing = nil
      return
    }
    if inBand(point) || panes == nil {
      panes?.endDrag()
      landing = (id, index(at: point.x, open: open))
    } else if let window = NSApp.keyWindow, let pointer = window.pointerInContent {
      landing = nil
      panes?.dragMoved(id, to: pointer)
    }
  }

  private func dropped(_ id: String, at point: CGPoint) {
    let was = landing
    landing = nil
    if panes?.isCancelled(id) == true {
      panes?.dragEnded(id, at: .zero)
    } else if inBand(point) || panes == nil {
      panes?.endDrag()
      if let was { store.moveTab(id, to: was.index) }
    } else if let window = NSApp.keyWindow, let pointer = window.pointerInContent {
      panes?.dragEnded(id, at: pointer)
    } else {
      panes?.endDrag()
    }
  }

  /// The index a tab lands at for a pointer at `x`: before the first tab whose middle is right of it.
  private func index(at x: CGFloat, open: [SessionTabState]) -> Int {
    open.firstIndex { (frames[$0.id]?.midX ?? .infinity) > x } ?? open.count
  }

  /// Where the landing line goes for `index`.
  private func edge(_ index: Int, open: [SessionTabState]) -> CGFloat? {
    if index < open.count { return frames[open[index].id]?.minX }
    return open.last.flatMap { frames[$0.id]?.maxX }
  }
}

/// One tab: the live status glyph and the title. Under the pointer the glyph's place shows × (PRD v1.296 turns the
/// tab's agent mark into ×; 138's tab draws no mark, so × takes the glyph's place and the tab keeps its width).
private struct SessionTab: View {
  let tab: SessionTabState
  /// The selected tab is darker than the capsule in both appearances (Figma 138′, PRD v1.333): #141414 on the dark
  /// capsule, #E6E6E6 on the light one. Fixed components: a system fill is lighter than the glass in dark.
  static let selectedFill = NSColor.dynamic(
    light: NSColor(srgbRed: 0xE6 / 255, green: 0xE6 / 255, blue: 0xE6 / 255, alpha: 1),
    dark: NSColor(srgbRed: 0x14 / 255, green: 0x14 / 255, blue: 0x14 / 255, alpha: 1))
  let selected: Bool
  /// Shown in another pane or window: a hairline outline (142A).
  let elsewhere: Bool
  let panes: PaneLayout?
  /// 移到新窗口; nil without several windows.
  let moveOut: (() -> Void)?
  let select: () -> Void
  let close: ([String]) -> Void
  @State private var hovering = false
  @Environment(StatusStore.self) private var status
  @Environment(SessionTabs.self) private var sessions
  @Environment(WorkspaceStore.self) private var store

  var body: some View {
    #if DEBUG
      let _ = StatusPreview.noteDrawn("tab:\(tab.id)")
    #endif
    if sessions.renaming == tab.id {
      TabNameField(title: tab.title) { name, refocus in
        sessions.renaming = nil
        if let name { store.renameSession(tab.id, name) }
        // ↵ / Esc: the keyboard back to the shown session's terminal, not left in the toolbar.
        if refocus && selected {
          let cli = store.isCLI(tab.id)
          DispatchQueue.main.async { focusSessionView(tab.id, cli: cli) }
        }
      }
    } else {
      button
        // Dragged into the panes, the tab steps back while the chip follows the pointer (141L).
        .opacity(panes?.drag?.id == tab.id ? 0.4 : 1)
        .walkFrame("tab:\(tab.id)")
    }
  }

  private var button: some View {
    Button(action: select) {
      HStack(spacing: 6) {
        StatusGlyph(status: status.live(tab.id).glyph)
          .opacity(hovering ? 0 : 1)
        Text(verbatim: tab.title)
          .font(.system(size: 13, weight: .medium))
          .lineLimit(1)
      }
      .padding(.leading, 10)
      .padding(.trailing, 12)
      .frame(height: 32)
      .background {
        if selected {
          Capsule().fill(Color(nsColor: Self.selectedFill))
        } else if elsewhere {
          Capsule().strokeBorder(.separator, lineWidth: 1)
        }
      }
      .contentShape(.capsule)
    }
    .buttonStyle(.plain)
    .overlay(alignment: .leading) {
      if hovering {
        Button {
          close([tab.id])
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 16, height: 16)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.leading, 10)
        .help(Text("关闭会话"))
        .accessibilityLabel(Text("关闭会话"))
      }
    }
    .onHover { hovering = $0 }
    .simultaneousGesture(
      TapGesture(count: 2).onEnded {
        if !store.isPreview { sessions.renaming = tab.id }
      }
    )
    // 141K (tab-actions.ts `openTabContextMenu`).
    .contextMenu {
      Button("重命名") { sessions.renaming = tab.id }
        .disabled(store.isPreview)
      Button("在右侧分屏") { panes?.splitTabRight(tab.id) }
        .keyboardShortcut("d")
        .disabled(panes == nil)
      Button("移到新窗口") { moveOut?() }
        .disabled(moveOut == nil || store.isPreview)
      Divider()
      Button("关闭会话") { close([tab.id]) }
        .keyboardShortcut("w")
      Button("关闭其他会话") { close(sessions.tabs(of: tab.id).filter { $0 != tab.id }) }
        .disabled(sessions.tabs(of: tab.id).count < 2)
    }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// A tab as a field for the session's name (Figma 140F): it has the keyboard and the whole name selected as soon as it
/// shows, so typing replaces the name; ↵ or a click elsewhere saves it, Esc keeps the old one (Tabs.tsx). An AppKit
/// field, since `@FocusState` did not bring the keyboard to a field in the toolbar. The toolbar stretches a bezeled
/// field to its glass, which pushed the focus ring past the glass; so the field draws no bezel, the capsule and its
/// hairline are drawn here, 24 pt high and inset from the strip's ends, and the system focus ring follows the capsule
/// inside the glass. `done` gets the typed name (nil for Esc) and whether the keyboard should go back to the session
/// (↵ and Esc; a click elsewhere gave it to what was clicked).
private struct TabNameField: View {
  let title: String
  let done: (_ name: String?, _ refocus: Bool) -> Void

  var body: some View {
    NameField(title: title, done: done)
      .frame(width: max(120, title.reduce(32) { $0 + ($1.isASCII ? 8 : 14) }), height: 24)
      .background(Capsule().fill(Color(nsColor: .textBackgroundColor)))
      .overlay(Capsule().strokeBorder(.separator, lineWidth: 1))
      .padding(.horizontal, 4)
      .frame(height: 32)
  }
}

private struct NameField: NSViewRepresentable {
  let title: String
  let done: (String?, Bool) -> Void

  func makeNSView(context: Context) -> FocusedTextField {
    let field = FocusedTextField(string: title)
    field.cell = CenteredCell(textCell: title)
    field.font = .systemFont(ofSize: 13, weight: .medium)
    field.isEditable = true
    field.isBezeled = false
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .exterior
    field.placeholderString = title
    field.lineBreakMode = .byClipping
    field.cell?.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.delegate = context.coordinator
    return field
  }

  func updateNSView(_ field: FocusedTextField, context: Context) {
    context.coordinator.done = done
  }

  /// The whole capsule, not the text's own height: the focus ring goes round the field's bounds.
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: FocusedTextField, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 120, height: proposal.height ?? 24)
  }

  func makeCoordinator() -> Coordinator { Coordinator(done: done) }

  @MainActor
  final class Coordinator: NSObject, NSTextFieldDelegate {
    var done: (String?, Bool) -> Void
    private var ended = false

    init(done: @escaping (String?, Bool) -> Void) { self.done = done }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      switch selector {
      case #selector(NSResponder.insertNewline(_:)): end(textView.string, refocus: true)
      case #selector(NSResponder.cancelOperation(_:)): end(nil, refocus: true)
      default: return false
      }
      return true
    }

    /// The field lost the keyboard: a click elsewhere, Tab, or the window closing.
    func controlTextDidEndEditing(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      end(field.stringValue, refocus: false)
    }

    private func end(_ name: String?, refocus: Bool) {
      guard !ended else { return }
      ended = true
      done(name, refocus)
    }
  }
}

/// Takes the keyboard, with its text selected, when it first comes into a window (not again when the toolbar moves it,
/// which would select what was typed); its focus ring is a capsule round its bounds.
private final class FocusedTextField: NSTextField {
  private var focusedOnce = false

  override var focusRingMaskBounds: NSRect { bounds }

  override func drawFocusRingMask() {
    let radius = bounds.height / 2
    NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil, !focusedOnce else { return }
    focusedOnce = true
    // A turn later: a menu that chose 重命名 has closed by then and gives the keyboard back first.
    DispatchQueue.main.async { [weak self] in
      guard let self, let window = self.window, window.makeFirstResponder(self) else { return }
      self.currentEditor()?.selectAll(nil)
    }
  }
}

/// The text, and the field editor over it, centred in the capsule's height and clear of its round ends.
private final class CenteredCell: NSTextFieldCell {
  override func titleRect(forBounds rect: NSRect) -> NSRect {
    let inset = rect.insetBy(dx: 8, dy: 0)
    let height = min(inset.height, cellSize(forBounds: inset).height)
    return NSRect(x: inset.minX, y: inset.minY + (inset.height - height) / 2, width: inset.width, height: height)
  }

  override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
    super.drawInterior(withFrame: titleRect(forBounds: cellFrame), in: controlView)
  }

  override func edit(
    withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?
  ) {
    super.edit(
      withFrame: titleRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate, event: event)
  }

  override func select(
    withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int,
    length selLength: Int
  ) {
    super.select(
      withFrame: titleRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate, start: selStart,
      length: selLength)
  }
}
