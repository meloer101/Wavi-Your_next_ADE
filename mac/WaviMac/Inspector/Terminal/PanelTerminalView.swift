// The right panel's 终端 view (Figma 138L; PRD F17; src/renderer/panels/terminal/TerminalView.tsx): plain shells in the
// shown session's worktree (PanelTerminals), drawn with the session terminal's engine (TerminalSurface) on the content
// background, 14 / 12 pt inside it. With two or more shells a row of tabs sits above it (Electron's, 26 high); the
// shown tab always carries its ×, the others on hover. A new shell opens from the pane header's + (PanelTerminalNew).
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
      VStack(alignment: .leading, spacing: 6) {
        if tabs.ids.count > 1 {
          ScrollView(.horizontal) {
            HStack(spacing: 2) {
              ForEach(tabs.ids, id: \.self) { id in
                PanelTerminalTab(
                  title: panel.title(id), active: id == tabs.active,
                  select: { panel.select(id) },
                  close: { panel.close(id) })
              }
            }
          }
          .scrollIndicators(.hidden)
          .accessibilityElement(children: .contain)
          .accessibilityLabel(Text("终端"))
        }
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
        .onChange(of: tabs.active, initial: true) { previous, active in
          panel.host(active, window: window, previous: previous)
        }
        .onDisappear { panel.unhost(panel.tabs(worktree.id).active, window: window) }
      }
      .task(id: worktree) { panel.show(worktree) }
    } else {
      Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

/// One shell's tab: its title (the shell's own, else its name) and ×.
private struct PanelTerminalTab: View {
  let title: String
  let active: Bool
  let select: () -> Void
  let close: () -> Void
  @State private var hovered = false

  var body: some View {
    HStack(spacing: 6) {
      Button(action: select) {
        Text(verbatim: title)
          .font(.system(size: 11, design: .monospaced))
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxHeight: .infinity)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)  // plain: the tab around it draws its hover (StatePane)
      .accessibilityAddTraits(active ? [.isSelected] : [])
      Button(action: close) {
        Image(systemName: "xmark")
          .font(.system(size: 9, weight: .semibold))
          .frame(width: 12, height: 12)
          .contentShape(.rect)
      }
      .buttonStyle(StateButtonStyle(minSide: 18))
      .help(Text("关闭终端"))
      .accessibilityLabel(Text("关闭终端"))
      // Its place is kept, so a hovered tab never grows.
      .opacity(active || hovered ? 1 : 0)
    }
    .foregroundStyle(active ? .primary : .secondary)
    .padding(.leading, 10)
    .padding(.trailing, 6)
    .frame(maxWidth: 200, minHeight: 26, maxHeight: 26)
    .background {
      if active {
        RoundedRectangle(cornerRadius: 6).fill(.fill.secondary)
      } else if hovered {
        StatePane(shape: .rounded(6))
      }
    }
    .onHover { hovered = $0 }
  }
}

/// The pane header's + of the 终端 view (Electron's 新建终端): a new shell in the worktree, shown and given the keyboard.
struct PanelTerminalNew: View {
  let context: InspectorContext
  @Environment(Terminals.self) private var terminals

  var body: some View {
    Button {
      guard let worktree = terminals.panel.worktree(for: context) else { return }
      terminals.panel.open(worktree, focus: true)
    } label: {
      Image(systemName: "plus")
        .foregroundStyle(.secondary)
        .frame(minWidth: 16, minHeight: 24)
        .contentShape(.rect)
    }
    .buttonStyle(.stateIcon)
    .help(Text("新建终端"))
    .accessibilityLabel(Text("新建终端"))
  }
}
