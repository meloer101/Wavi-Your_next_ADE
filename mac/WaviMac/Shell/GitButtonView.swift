// The git split button in the session toolbar (Figma 138A, 139H menu, 139I conflict state, 139O result line; the
// Electron app's src/renderer/session-header/GitButton.tsx): the label is the worktree's next git step and runs it
// (also ⇧⌘M); ⌄ opens every step in a fixed order, those that cannot run greyed with why. While a step runs the button
// keeps its name with the running glyph. The result is one line under the button, right-aligned with it.
import AppKit
import SwiftUI
import WaviKit

struct GitSplitButton: View {
  let session: String
  @Environment(GitButtons.self) private var buttons
  @State private var anchor = MenuAnchor.Box()

  var body: some View {
    if let place = buttons.place(session), let state = buttons.state(place) {
      let running = buttons.running[place.path]
      let shown = running.flatMap { GitButton.stepOf(state, $0) } ?? state.primary.step
      let blocked = shown.blocker != nil
      HStack(spacing: 5) {
        Button {
          Task { await buttons.run(shown.id, place) }
        } label: {
          Label {
            HStack(spacing: 5) {
              Text(verbatim: GitMenu.title(shown))
              if running == nil, let count = shown.count {
                Text(verbatim: GitMenu.countText(count)).foregroundStyle(.secondary)
              }
            }
          } icon: {
            if running != nil {
              StatusGlyph(status: .running)
            } else {
              Image(systemName: GitMenu.symbol(state.primary.id, alert: state.primary.alert))
            }
          }
        }
        .buttonStyle(.plain)
        .labelStyle(.titleAndIcon)
        .disabled(running != nil || blocked)
        .keyboardShortcut("m", modifiers: [.command, .shift])
        .help(Text(verbatim: state.primary.blocker ?? state.primary.hint))
        Button {
          open(state, place)
        } label: {
          Image(systemName: "chevron.down")
        }
        .buttonStyle(.plain)
        .disabled(running != nil)
        .accessibilityLabel(Text("更多 git 操作"))
      }
      .padding(.horizontal, 12)
      .fixedSize()
      .background(MenuAnchor(box: anchor))
      .accessibilityElement(children: .contain)
      .accessibilityLabel(Text(verbatim: "Git"))
      #if DEBUG
        .task {
          // `-WaviGitPreview menu`: the menu open for the screenshot (139H / 139I).
          guard GitButtonPreview.opensMenu else { return }
          try? await Task.sleep(for: .seconds(2))
          open(state, place)
        }
      #endif
    }
  }

  private func open(_ state: GitButtonState, _ place: GitPlace) {
    // The result line sits where the menu opens.
    buttons.dismiss(place.path)
    guard let view = anchor.view else { return }
    GitMenu.popUp(GitMenu.items(state), in: view) { id in
      Task { await buttons.run(id, place) }
    }
  }
}

/// The ⌄ menu's rows (GitButton.tsx `openMenu`): the groups with a hairline between them; a row that cannot run is
/// greyed with why as its tooltip; the primary shows ⇧⌘M, the others their ↑N / ↓N.
struct GitMenuItem: Equatable {
  let id: GitStepId
  let label: String
  let count: String?
  let enabled: Bool
  let reason: String?
  let primary: Bool
}

@MainActor
enum GitMenu {
  static func items(_ state: GitButtonState) -> [[GitMenuItem]] {
    state.menu.map { group in
      group.map { step in
        let primary = state.primary.id == step.id && step.blocker == nil
        return GitMenuItem(
          id: step.id, label: step.label, count: primary ? nil : step.count.map(countText),
          enabled: step.blocker == nil,
          reason: step.blocker, primary: primary)
      }
    }
  }

  static func countText(_ count: GitCount) -> String { "\(count.way == .up ? "↑" : "↓")\(count.n)" }

  /// The button's label: the step's, but 解决冲突 for the conflict hand-off (139I; the menu row names the agent).
  static func title(_ step: GitStep) -> String {
    step.id == .resolve ? String(localized: "解决冲突") : step.label
  }

  static func symbol(_ id: GitStepId, alert: Bool) -> String {
    if alert { return "exclamationmark.triangle.fill" }
    switch id {
    case .commit, .approve: return "checkmark"
    case .push, .pushBase: return "arrow.up"
    case .pull, .pullBase: return "arrow.down"
    case .update: return "arrow.triangle.2.circlepath"
    case .merge, .mergePr: return "arrow.triangle.merge"
    case .pr, .openPr: return "arrow.trianglehead.pull"
    case .review: return "text.magnifyingglass"
    case .archive: return "archivebox"
    case .continue: return "play"
    case .abort: return "xmark"
    case .resolve, .mergeRemote: return "exclamationmark.triangle.fill"
    }
  }

  /// Pops the menu up under `view`; `run` gets the row picked.
  static func popUp(_ groups: [[GitMenuItem]], in view: NSView, run: @escaping (GitStepId) -> Void) {
    let target = Target(run: run)
    let menu = NSMenu()
    menu.autoenablesItems = false
    for (index, group) in groups.enumerated() {
      if index > 0 { menu.addItem(.separator()) }
      for row in group {
        let item = NSMenuItem(title: row.label, action: #selector(Target.pick(_:)), keyEquivalent: "")
        item.target = target
        item.representedObject = row.id.rawValue
        item.isEnabled = row.enabled
        item.toolTip = row.reason
        if row.primary {
          item.keyEquivalent = "m"
          item.keyEquivalentModifierMask = [.command, .shift]
        } else if let count = row.count {
          item.attributedTitle = titled(row.label, count: count, enabled: row.enabled)
        }
        menu.addItem(item)
      }
    }
    let below = view.isFlipped ? view.bounds.maxY + 6 : -6
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: below), in: view)
    withExtendedLifetime(target) {}
  }

  /// The label with its count right-aligned where the shortcuts go, in the tertiary colour (139H's ↑2 / ↓3).
  private static func titled(_ label: String, count: String, enabled: Bool) -> NSAttributedString {
    let font = NSFont.menuFont(ofSize: 0)
    let paragraph = NSMutableParagraphStyle()
    paragraph.tabStops = [NSTextTab(textAlignment: .right, location: 200)]
    let title = NSMutableAttributedString(
      string: label,
      attributes: [
        .font: font, .paragraphStyle: paragraph,
        .foregroundColor: enabled ? NSColor.labelColor : NSColor.disabledControlTextColor,
      ])
    title.append(
      NSAttributedString(
        string: "\t\(count)",
        attributes: [.font: font, .paragraphStyle: paragraph, .foregroundColor: NSColor.tertiaryLabelColor]))
    return title
  }

  private final class Target: NSObject {
    let run: (GitStepId) -> Void
    init(run: @escaping (GitStepId) -> Void) { self.run = run }

    @objc func pick(_ item: NSMenuItem) {
      guard let raw = item.representedObject as? String, let id = GitStepId(rawValue: raw) else { return }
      run(id)
    }
  }
}

/// The AppKit view under the split button, for the menu to pop up from.
struct MenuAnchor: NSViewRepresentable {
  @MainActor
  final class Box {
    weak var view: NSView?
  }

  let box: Box

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    box.view = view
    return view
  }

  func updateNSView(_ view: NSView, context: Context) { box.view = view }
}

/// The session screen's side of the git button: it follows the shown worktree's git state, hands the window's status
/// and selection to the button, and draws the result line under the button (139O).
struct GitButtonOverlay: ViewModifier {
  let session: String
  let select: (String?) -> Void
  @Environment(GitButtons.self) private var buttons
  @Environment(WorktreeWatches.self) private var watches
  @Environment(StatusStore.self) private var status

  /// The button's trailing edge from the window's (Figma 139O: the panel buttons, … and their gaps to its right).
  static let trailing: CGFloat = 205

  func body(content: Content) -> some View {
    let place = buttons.place(session)
    content
      .overlay(alignment: .topTrailing) {
        if let place, let result = buttons.result(place) {
          GitResultLine(place: place, result: result)
            .padding(.trailing, Self.trailing)
        }
      }
      .task(id: place?.path) {
        if let place { await buttons.follow(place, watches: watches) }
      }
      .onAppear {
        buttons.status = status
        buttons.select = select
      }
  }
}

/// 已提交 3 个文件 · 撤销 (139O): 12 pt secondary, 撤销 in the accent colour. A failure says why after it; a result that
/// went through keeps its detail in the tooltip.
struct GitResultLine: View {
  let place: GitPlace
  let result: GitResult
  @Environment(GitButtons.self) private var buttons

  var body: some View {
    HStack(spacing: 6) {
      if result.pending { StatusGlyph(status: .running, size: 11) }
      Text(verbatim: result.text)
        .foregroundStyle(.secondary)
      if !result.ok, let detail = result.detail, !detail.isEmpty {
        Text(verbatim: detail)
          .foregroundStyle(.tertiary)
          .truncationMode(.middle)
      }
      if let undo = result.undo, !undoGone(undo) {
        Button {
          Task { await buttons.takeBack(place, undo) }
        } label: {
          Text("撤销").fontWeight(.medium)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
      }
    }
    .font(.system(size: 12))
    .lineLimit(1)
    .frame(maxWidth: 420, alignment: .trailing)
    .help(Text(verbatim: result.ok ? result.detail ?? "" : ""))
    .onHover { inside in
      if inside { buttons.held = place.path } else { buttons.release(place.path) }
    }
    .accessibilityElement(children: .combine)
  }

  /// A PR merged meanwhile cannot be closed.
  private func undoGone(_ undo: GitUndo) -> Bool {
    guard case .closePr(let number, _, _, _, _, _) = undo, let pr = buttons.services.prStatus(place.path)?.pr else {
      return false
    }
    return pr.number == number && pr.state == .merged
  }
}
