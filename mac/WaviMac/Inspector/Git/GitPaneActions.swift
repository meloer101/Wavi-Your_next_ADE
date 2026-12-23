// Git's items in the toolbar over the right panel (Figma 138H, 174D; GitView.tsx): the graph's scope, 拉取
// (`git fetch --all --prune`), 刷新 (the graph from the top) and 更多, whose menu shows or hides the remote-tracking
// branches of 全部分支.
import SwiftUI

/// The graph's scope as a pop-up (Figma 138H Graph Bar, 174D).
struct GitScopePicker: View {
  /// The worktree whose graph it is; nil in the preview, where a choice does nothing.
  let root: String?

  @Environment(GitGraphStore.self) private var store

  var body: some View {
    let state = root.map(store.state) ?? RootGraph()
    Menu {
      Picker(
        selection: Binding(get: { state.scope }, set: { scope in if let root { store.setScope(root, scope) } })
      ) {
        ForEach(GitScope.allCases) { Text($0.title).tag($0) }
      } label: {
        EmptyView()
      }
      .pickerStyle(.inline)
      .labelsHidden()
    } label: {
      PanePopUpLabel(text: Text(state.scope.title))
    }
    .menuStyle(.button)
    .buttonStyle(.stateChip)
    .menuIndicator(.hidden)
    .fixedSize()
    .glassEffect(.regular, in: .capsule)
  }
}

struct GitPaneActions: View {
  /// The worktree the actions work on; nil in the preview, where they do nothing.
  let root: String?

  @Environment(GitGraphStore.self) private var store

  var body: some View {
    let state = root.map(store.state) ?? RootGraph()
    if state.fetching {
      // While `git fetch` runs the button turns into a spinner (GitView.tsx spins its icon and says 正在拉取…); a
      // failure is the graph bar's 拉取失败 line, a success is the graph's new refs.
      ProgressView()
        .controlSize(.small)
        .scaleEffect(0.8)
        .frame(width: 32, height: 32)
        .help(Text("正在拉取…"))
        .accessibilityLabel(Text("正在拉取…"))
    } else {
      PaneAction(title: "拉取", symbol: "arrow.down.circle") {
        if let root { Task { await store.fetch(root) } }
      }
    }
    PaneAction(title: "刷新", symbol: "arrow.clockwise") {
      if let root { Task { await store.refresh(root) } }
    }
    Menu {
      Toggle(
        "显示远程分支",
        isOn: Binding(
          get: { state.remotes },
          set: { remotes in if let root { store.setRemotes(root, remotes) } })
      )
      .disabled(state.scope != .all)
    } label: {
      PaneIcon(symbol: "ellipsis")
    }
    .menuStyle(.button)
    .buttonStyle(.stateIcon)
    .menuIndicator(.hidden)
    .fixedSize()
    .help(Text("更多"))
    .accessibilityLabel(Text("更多"))
  }
}
