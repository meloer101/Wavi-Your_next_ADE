// The right panel's 终端 view (Figma 138L; PRD F17; src/renderer/panels/terminal/TerminalView.tsx): plain shells in the
// shown session's worktree (PanelTerminals), drawn with the session terminal's engine (TerminalSurface) on the content
// background, 14 / 12 pt inside a rounded well. The shells' tabs and + are in the toolbar (PanelTerminalTabs).
// A shell shown in two windows' 终端 views is drawn in the one that showed it last (PanelTerminals.hosts).
import SwiftUI
import WaviCore

struct PanelTerminalView: View {
  let context: InspectorContext
  @Environment(Terminals.self) private var terminals
  @Environment(\.windowKey) private var window

  var body: some View {
    let panel = terminals.panel
    if case .ready(let daemon) = terminals.phase, let worktree = panel.worktree(for: context) {
      let tabs = panel.tabs(worktree.id)
      ZStack(alignment: .topLeading) {
        Color(nsColor: .sessionColumn)
        // Shown in another window's 终端 view after this one: drawn there, this area stays empty (ROADMAP N6 G2).
        if let active = tabs.active, let request = panel.requests[active], panel.draws(active, window: window) {
          TerminalSurface(
            terminal: daemon.terminal(active), request: request, held: terminals.isHeld(active),
            takesFocus: active == panel.focused
          )
          .id(active)
          .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .clipShape(.rect(cornerRadius: InspectorPanel.wellRadius))
      .onChange(of: tabs.active, initial: true) { previous, active in
        panel.host(active, window: window, previous: previous)
      }
      .onDisappear { panel.unhost(panel.tabs(worktree.id).active, window: window) }
      .task(id: worktree) { panel.show(worktree) }
    } else {
      Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

/// The panel's shells in the toolbar, then + (Electron's 新建终端): a new shell in the worktree, shown and given the
/// keyboard.
struct PanelTerminalTabs: View {
  let context: InspectorContext
  @Environment(Terminals.self) private var terminals

  var body: some View {
    let panel = terminals.panel
    if let worktree = panel.worktree(for: context) {
      let tabs = panel.tabs(worktree.id)
      PaneTabs(
        tabs: tabs.ids.map { PaneTabItem(id: $0, title: panel.title($0)) }, current: tabs.active,
        newTitle: "新建终端", closeTitle: "关闭终端",
        select: { panel.select($0) }, close: { panel.close($0) }, add: { panel.open(worktree, focus: true) })
    }
  }
}
