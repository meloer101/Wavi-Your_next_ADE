// ⌘D / ⇧⌘D's new pane (Figma 139K, the pane 选一个会话): the sessions the sidebar lists and no pane of any window shows
// (PRD F20 · 多窗口), in sidebar order, filtered as you type (the overview's filter: `p:` project, `s:` status, words);
// ↑↓ choose, ⏎ shows one, Esc cancels the pane (split/SplitArea.tsx PanePicker, model.ts pickerRows). While its field
// has the keyboard no session pane is the focused one. Clicking a session in the sidebar, ⌘K or ⌘N fill it too (PaneLayout.reconcile).
import SwiftUI
import WaviKit

struct PanePicker: View {
  let layout: PaneLayout
  let store: WorkspaceStore
  let active: String
  @FocusState private var focused: Bool
  /// The highlight is drawn once ↑ / ↓ or the pointer moved it (139K draws the list without one).
  @State private var moved = false
  @Environment(SessionTabs.self) private var tabs
  @Environment(StatusStore.self) private var status
  @Environment(AppWindows.self) private var windows: AppWindows?

  var body: some View {
    let rows = rows
    let at = min(layout.pickerAt, max(0, rows.count - 1))
    #if DEBUG
      let _ = SplitCheck.notePicker(rows.map(\.id))
    #endif
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Text("选一个会话")
          .font(.system(size: 13, weight: .medium))
          .frame(maxWidth: .infinity, alignment: .leading)
        Button(action: cancel) {
          Image(systemName: "xmark")
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 16, height: 16)
            .contentShape(.rect)
        }
        .buttonStyle(.stateIcon)
        .help(Text("取消这一格"))
        .accessibilityLabel(Text("取消这一格"))
      }
      .padding(.leading, 10)
      .frame(height: 28)
      .padding(.horizontal, 8)
      .padding(.top, 4)
      TextField("筛选", text: Bindable(layout).pickerFilter)
        .textFieldStyle(.roundedBorder)
        .focused($focused)
        .accessibilityLabel(Text("搜索会话"))
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
          guard !rows.isEmpty else { return .handled }
          moved = true
          layout.pickerAt = min(rows.count - 1, max(0, at + (press.key == .downArrow ? 1 : -1)))
          return .handled
        }
        .onKeyPress(.escape) {
          cancel()
          return .handled
        }
        .onSubmit {
          if rows.indices.contains(at) { pick(rows[at].id) }
        }
        .onChange(of: layout.pickerFilter) {
          layout.pickerAt = 0
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
      if rows.isEmpty {
        Text(layout.pickerFilter.isEmpty ? "没有其他会话了。⌘N 新建一个" : "没有匹配的会话")
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 18)
          .padding(.top, 16)
        Spacer(minLength: 0)
      } else {
        ScrollView {
          VStack(spacing: 2) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
              Button {
                pick(row.id)
              } label: {
                SessionRow(row: row)
                  .padding(.leading, 8)
                  .padding(.trailing, 10)
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .background(.primary.opacity(moved && index == at ? 0.11 : 0), in: .rect(cornerRadius: 8))
                  .contentShape(.rect)
              }
              .buttonStyle(.plain)  // plain: the row is highlighted under the pointer and the arrow keys alike
              .padding(.horizontal, 10)
              .onHover { inside in
                if inside {
                  moved = true
                  layout.pickerAt = index
                }
              }
              .accessibilityAddTraits(moved && index == at ? .isSelected : [])
            }
          }
          .padding(.horizontal, 8)
          .padding(.top, 12)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .onChange(of: focused) { _, now in layout.picking = now }
    .onChange(of: layout.pickerFocusRequest, initial: true) {
      DispatchQueue.main.async { focused = true }
    }
    .onDisappear { layout.picking = false }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text("选择这一格显示的会话"))
  }

  /// Every session the sidebar lists (folded projects too) that no pane of any window shows, in sidebar order, that the
  /// filter keeps.
  private var rows: [SessionRowState] {
    let shown = Set(layout.shown(active)).union(windows?.shownAnywhere ?? [])
    let tokens = FilterTokens(layout.pickerFilter)
    let tiles = Dictionary(store.shell.board.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var rows: [SessionRowState] = []
    for group in tabs.open(store.shell.groups) {
      for row in group.rows where !shown.contains(row.id) {
        var tile =
          tiles[row.id]
          ?? BoardTileState(
            id: row.id, title: row.title, agent: row.agent, status: row.status, action: row.action, meta: group.name)
        if !store.isPreview { tile = tile.live(status.live(row.id)) }
        if tokens.matches(tile) { rows.append(row) }
      }
    }
    return rows
  }

  private func pick(_ id: String) {
    focused = false
    layout.setActive(layout.pick(id) ?? id)
  }

  private func cancel() {
    focused = false
    layout.setActive(layout.close(SplitNode.pickerPane, active: active) ?? active)
  }
}
