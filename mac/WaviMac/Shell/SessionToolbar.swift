// The session screen's toolbar (Figma 138A): the worktree's session tabs on the leading side; on the trailing side
// 恢复后发送“继续” and the usage meter (Usage/, Figma 139J), the git split button, the four panel buttons and … for
// 终端 / 模拟器. Toolbar items, so the system draws the glass and its shadows.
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
    if UsageMeter.face(session: selectedTab, kind: kind, now: now) != nil {
      ToolbarItem(placement: .primaryAction) {
        UsageMeter(session: selectedTab, kind: kind)
      }
      ToolbarSpacer(.fixed, placement: .primaryAction)
    }
    ToolbarItem(placement: .primaryAction) {
      // The git split button: the next git step, ⌄ lists every step (PRD v1.257 / v1.261; the menu comes with N4).
      // Two controls in one item, so the glass is one capsule with no divider (Menu's own split style draws one).
      HStack(spacing: 5) {
        Button {
        } label: {
          Label {
            HStack(spacing: 5) {
              Text(worktree.gitStep.title)
              if let ahead = worktree.gitStep.ahead {
                Text(verbatim: "↑\(ahead)").foregroundStyle(.secondary)
              }
            }
          } icon: {
            Image(systemName: worktree.gitStep.symbol)
          }
        }
        .buttonStyle(.plain)
        .labelStyle(.titleAndIcon)
        Menu {
          Button {
          } label: {
            Text(worktree.gitStep.title)
          }
        } label: {
          Image(systemName: "chevron.down")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel(Text("更多 git 操作"))
      }
      .padding(.horizontal, 12)
      .fixedSize()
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

  var body: some View {
    #if DEBUG
      let _ = StatusPreview.noteDrawn("tab:\(tab.id)")
    #endif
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
    .contextMenu {
      Button("关闭会话") { close([tab.id]) }
      Button("关闭其他会话") { close(sessions.tabs(of: tab.id).filter { $0 != tab.id }) }
        .disabled(sessions.tabs(of: tab.id).count < 2)
    }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
