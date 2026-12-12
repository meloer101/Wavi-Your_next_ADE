// The session screen's toolbar (Figma 138A): the worktree's session tabs on the leading side; on the trailing side
// 恢复后发送“继续” and the usage meter (Usage/, Figma 139J), the git split button, the four panel buttons and … (Figma
// 140E: 终端 / 模拟器, then 重命名… / 在 Finder 中显示 / 复制路径 / 关闭会话; 移到新窗口 comes with several windows, P6).
// Toolbar items, so the system draws the glass and its shadows. A tab turns into a field for its name on a double click
// or 重命名… (Figma 140F).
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

  /// The shown agent is up and its status cannot follow its hooks (SessionHeader.tsx `agentUp && hooks === 'unavailable'`):
  /// the toolbar says the status follows the title only.
  private var hooksDegraded: Bool {
    let _ = live.glyph
    guard let kind, kind != .shell, status.hooksHealth.degraded(selectedTab) else { return false }
    let phase = status.state(selectedTab)?.phase
    return phase != nil && phase != .notStarted && phase != .exited
  }

  var body: some ToolbarContent {
    ToolbarItem(placement: .navigation) {
      SessionTabBar(tabs: worktree.tabs, selection: $selectedTab)
    }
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
    if UsageMeter.face(session: selectedTab, kind: kind, now: now) != nil {
      ToolbarItem(placement: .primaryAction) {
        UsageMeter(session: selectedTab, kind: kind)
      }
      ToolbarSpacer(.fixed, placement: .primaryAction)
    }
    ToolbarItem(placement: .primaryAction) {
      // The git split button (GitButtonView.swift): two controls in one item, so the glass is one capsule with no
      // divider (Menu's own split style draws one).
      GitSplitButton(session: selectedTab)
    }
    ToolbarSpacer(.fixed, placement: .primaryAction)
    ToolbarItemGroup(placement: .primaryAction) {
      ForEach([InspectorView.browser, .git, .worktree, .files]) { view in
        PanelToggle(view: view, inspector: $inspector)
      }
    }
    ToolbarSpacer(.fixed, placement: .primaryAction)
    ToolbarItem(placement: .primaryAction) {
      Menu {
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
/// (Figma 138A Tab Bar). Each tab's glyph is the session's live status.
struct SessionTabBar: View {
  let tabs: [SessionTabState]
  @Binding var selection: String
  @Environment(Overlays.self) private var overlays
  @Environment(SessionTabs.self) private var sessions

  var body: some View {
    HStack(spacing: 0) {
      ForEach(sessions.open(tabs)) { tab in
        SessionTab(tab: tab, selected: tab.id == selection) {
          selection = tab.id
        } close: { ids in
          if let next = sessions.request(ids, selected: selection) { selection = next }
        }
      }
      Button {
        overlays.newSession = true
      } label: {
        Image(systemName: "plus")
          .font(.system(size: 13, weight: .medium))
          .frame(width: 32, height: 32)
          .contentShape(.circle)
      }
      .buttonStyle(.plain)
      .help(Text("新建会话"))
    }
    .padding(.horizontal, 2)
  }
}

/// One tab: the live status glyph and the title. Under the pointer the glyph's place shows × (PRD v1.296 turns the
/// tab's agent mark into ×; 138's tab draws no mark, so × takes the glyph's place and the tab keeps its width).
private struct SessionTab: View {
  let tab: SessionTabState
  let selected: Bool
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
      TabNameField(title: tab.title) { name in
        sessions.renaming = nil
        if let name { store.renameSession(tab.id, name) }
      }
    } else {
      button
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
          Capsule().fill(.fill.secondary)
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
    .contextMenu {
      Button("重命名…") { sessions.renaming = tab.id }
        .disabled(store.isPreview)
      Divider()
      Button("关闭会话") { close([tab.id]) }
      Button("关闭其他会话") { close(sessions.tabs(of: tab.id).filter { $0 != tab.id }) }
        .disabled(sessions.tabs(of: tab.id).count < 2)
    }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// A tab as a field for the session's name (Figma 140F), the name selected: ↵ or a click elsewhere saves it, Esc keeps
/// the old one (Tabs.tsx). `done` gets the typed name, or nil for Esc.
private struct TabNameField: View {
  let title: String
  let done: (String?) -> Void
  @State private var text: String
  @State private var ended = false
  /// The field has had the keyboard: only then does losing it save (a menu closing may take it back first).
  @State private var hadFocus = false
  @FocusState private var focused: Bool

  init(title: String, done: @escaping (String?) -> Void) {
    self.title = title
    self.done = done
    _text = State(initialValue: title)
  }

  var body: some View {
    TextField(text: $text, prompt: Text(verbatim: title)) { EmptyView() }
      .textFieldStyle(.roundedBorder)
      .font(.system(size: 13, weight: .medium))
      .frame(width: max(120, title.reduce(32) { $0 + ($1.isASCII ? 8 : 14) }))
      .padding(.horizontal, 2)
      .focused($focused)
      .onSubmit { end(text) }
      .onExitCommand { end(nil) }
      .onChange(of: focused) { _, now in
        if now {
          hadFocus = true
        } else if hadFocus {
          end(text)
        } else {
          focused = true
        }
      }
      .onAppear {
        focused = true
        // The whole name selected, so typing replaces it.
        DispatchQueue.main.async { NSApp.keyWindow?.firstResponder.flatMap { $0 as? NSText }?.selectAll(nil) }
      }
  }

  private func end(_ name: String?) {
    guard !ended else { return }
    ended = true
    done(name)
  }
}
