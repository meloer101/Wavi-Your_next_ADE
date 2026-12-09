// The sidebar (Figma 138A Sidebar): 总览, one section per project with its session rows, 设置 at the bottom.
// A source list in NavigationSplitView's sidebar column, so the system draws the floating glass and selection.
import SwiftUI

/// What the sidebar selects: the overview or one session row.
enum SidebarSelection: Hashable {
  case overview
  case session(String)
}

struct Sidebar: View {
  let groups: [ProjectGroupState]
  @Binding var selection: SidebarSelection?
  @State private var collapsed: Set<String> = []

  var body: some View {
    List(selection: $selection) {
      Label("总览", systemImage: "square.grid.2x2")
        .tag(SidebarSelection.overview)
      ForEach(groups) { group in
        Section(group.name, isExpanded: expanded(group.id)) {
          ForEach(group.rows) { row in
            SessionRow(row: row, selected: selection == .session(row.id))
              .tag(SidebarSelection.session(row.id))
          }
        }
      }
    }
    .listStyle(.sidebar)
    .safeAreaInset(edge: .bottom) {
      Button {
      } label: {
        Label("设置", systemImage: "gearshape")
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .padding(.horizontal, 18)
      .padding(.bottom, 14)
    }
    .navigationSplitViewColumnWidth(min: 220, ideal: 264, max: 360)
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button("新建会话", systemImage: "square.and.pencil") {}
      }
    }
  }

  private func expanded(_ id: String) -> Binding<Bool> {
    Binding(
      get: { !collapsed.contains(id) },
      set: { isExpanded in
        if isExpanded { collapsed.remove(id) } else { collapsed.insert(id) }
      })
  }
}

/// One session: status, title, agent mark; below, the current action and the time since it changed.
struct SessionRow: View {
  let row: SessionRowState
  let selected: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 6) {
        StatusGlyph(status: row.status, turns: selected)
        Text(verbatim: row.title)
          .font(.system(size: 13, weight: .medium))
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        AgentMark(agent: row.agent, size: 14)
      }
      HStack(spacing: 6) {
        Text(verbatim: row.action)
          .foregroundStyle(
            row.status == .waiting ? AnyShapeStyle(SessionStatus.waiting.tint) : AnyShapeStyle(.secondary)
          )
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        Text(verbatim: row.time)
          .foregroundStyle(.tertiary)
      }
      .font(.system(size: 11))
      .padding(.leading, 22)
    }
    .padding(.vertical, 5)
  }
}
