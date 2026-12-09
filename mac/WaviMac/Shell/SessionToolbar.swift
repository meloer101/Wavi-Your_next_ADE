// The session screen's toolbar (Figma 138A): the worktree's session tabs on the leading side; on the trailing side
// the usage meter, the git split button, the four panel buttons and … for 终端 / 模拟器. Toolbar items, so the
// system draws the glass and its shadows.
import SwiftUI

struct SessionToolbar: ToolbarContent {
  let worktree: WorktreeState
  @Binding var selectedTab: String
  let usage: UsageState
  @Binding var inspector: InspectorView?

  var body: some ToolbarContent {
    ToolbarItem(placement: .navigation) {
      SessionTabBar(tabs: worktree.tabs, selection: $selectedTab)
    }
    ToolbarSpacer(.flexible)
    ToolbarItem(placement: .primaryAction) {
      Button {
      } label: {
        Label {
          HStack(spacing: 5) {
            Text(verbatim: "\(usage.percent)%")
            Text(verbatim: usage.resetsIn).foregroundStyle(.secondary)
          }
        } icon: {
          Image(systemName: "gauge.with.needle")
        }
      }
      .labelStyle(.titleAndIcon)
    }
    ToolbarSpacer(.fixed, placement: .primaryAction)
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

/// The worktree's sessions as tabs in one glass capsule, the selected one on the segmented control's fill, then +.
struct SessionTabBar: View {
  let tabs: [SessionTabState]
  @Binding var selection: String
  @Environment(Overlays.self) private var overlays

  var body: some View {
    HStack(spacing: 0) {
      ForEach(tabs) { tab in
        Button {
          selection = tab.id
        } label: {
          HStack(spacing: 6) {
            StatusGlyph(status: tab.status)
            Text(verbatim: tab.title)
              .font(.system(size: 13, weight: .medium))
              .lineLimit(1)
          }
          .padding(.leading, 10)
          .padding(.trailing, 12)
          .frame(height: 32)
          .background {
            if tab.id == selection {
              Capsule().fill(.fill.secondary)
            }
          }
          .contentShape(.capsule)
        }
        .buttonStyle(.plain)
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
