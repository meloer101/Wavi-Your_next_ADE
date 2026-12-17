import AppKit
import WaviKit

/// The tab strip's + menu (PRD F4 入口, v1.340): a GUI | CLI segment, then the current tab's agent (⌘T), the other
/// installed agents, the ones not installed greyed, then 终端 (new-session/model.ts `newTabMenu`). The segment starts at
/// the current tab's 界面; an agent that cannot run in the chosen one is greyed, its reason on hover, as 新建会话's 界面
/// row says (UiRow). AppKit, because a SwiftUI Menu holds no control.
@MainActor
enum NewTabMenu {
  /// One row: an agent or 终端 that starts a tab, or an agent not installed (never enabled).
  struct Row: Equatable {
    let kind: AgentKind
    let enabled: Bool
    /// Why an installed agent is greyed in this 界面.
    let reason: String?
    /// Shows ⌘T: the current tab's agent in its own 界面.
    let shortcut: Bool
  }

  /// The segment's first value: the current tab's 界面; on a terminal, the project's last 新建会话 choice, else GUI.
  static func firstUi(current: SessionUi?, project: String?) -> SessionUi {
    current ?? project.flatMap { NewSessionMemory.ui[$0] } ?? .gui
  }

  /// The menu's rows in `ui`, in groups split by separators.
  static func rows(current: AgentKind, currentUi: SessionUi?, ui: SessionUi, agents: AgentAvailability) -> [[Row]] {
    let installed = agents.listed
    let first: [AgentKind] = current == .shell || current.agent.map(installed.contains) == true ? [current] : []
    let others = installed.map { AgentKind.agent($0) }.filter { $0 != current }
    func row(_ kind: AgentKind) -> Row {
      if let line = UiRow.of(kind, choice: ui, agents), line.forced {
        return Row(kind: kind, enabled: false, reason: reason(line), shortcut: false)
      }
      let sameUi = kind == .shell || currentUi == ui
      return Row(kind: kind, enabled: true, reason: nil, shortcut: kind == current && sameUi)
    }
    var groups = [(first + others).map(row)]
    let missing = CliAgent.allCases.filter { !installed.contains($0) }
    if !missing.isEmpty {
      groups.append(missing.map { Row(kind: .agent($0), enabled: false, reason: nil, shortcut: false) })
    }
    if current != .shell { groups.append([row(.shell)]) }
    return groups
  }

  private static func reason(_ line: UiRow) -> String? {
    if let reason = line.guiReason { return String(ui: reason) }
    guard let needs = line.needs else { return nil }
    return needs.forGui ? String(ui: "GUI 要先装 \(needs.binary)") : String(ui: "CLI 要先装 \(needs.binary)")
  }

  /// The menu, not shown; `start` gets the row picked and the 界面 (nil for 终端).
  static func make(
    current: AgentKind, currentUi: SessionUi?, ui: SessionUi, agents: AgentAvailability,
    start: @escaping (AgentKind, SessionUi?) -> Void
  ) -> NSMenu {
    let target = Target(current: current, currentUi: currentUi, ui: ui, agents: agents, start: start)
    let menu = NSMenu()
    menu.autoenablesItems = false
    let segment = NSMenuItem()
    segment.view = target.segmentView()
    // The item keeps the target alive as long as the menu: NSMenu holds no action targets.
    segment.representedObject = target
    menu.addItem(segment)
    for (index, group) in rows(current: current, currentUi: currentUi, ui: ui, agents: agents).enumerated() {
      if index > 0 { menu.addItem(.separator()) }
      for row in group {
        let item = NSMenuItem(title: name(row.kind), action: #selector(Target.pick(_:)), keyEquivalent: "")
        item.target = target
        item.representedObject = row.kind.rawValue
        menu.addItem(item)
        target.items.append(item)
      }
    }
    target.apply()
    return menu
  }

  /// Pops the menu up under `view`.
  static func popUp(
    in view: NSView, current: AgentKind, currentUi: SessionUi?, ui: SessionUi, agents: AgentAvailability,
    start: @escaping (AgentKind, SessionUi?) -> Void
  ) {
    let menu = make(current: current, currentUi: currentUi, ui: ui, agents: agents, start: start)
    let below = view.isFlipped ? view.bounds.maxY + 6 : -6
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: below), in: view)
  }

  static func name(_ kind: AgentKind) -> String { kind.agent?.spec.label ?? String(ui: "终端") }

  /// The segment's and the rows' actions; the rows follow the segment while the menu is open.
  @MainActor
  final class Target: NSObject {
    let current: AgentKind
    let currentUi: SessionUi?
    let agents: AgentAvailability
    let start: (AgentKind, SessionUi?) -> Void
    private(set) var ui: SessionUi
    /// The rows' items, in the order `rows` gives them.
    var items: [NSMenuItem] = []
    private(set) var control: NSSegmentedControl?

    init(
      current: AgentKind, currentUi: SessionUi?, ui: SessionUi, agents: AgentAvailability,
      start: @escaping (AgentKind, SessionUi?) -> Void
    ) {
      self.current = current
      self.currentUi = currentUi
      self.ui = ui
      self.agents = agents
      self.start = start
    }

    func segmentView() -> NSView {
      let control = NSSegmentedControl(
        labels: ["GUI", "CLI"], trackingMode: .selectOne, target: self, action: #selector(switched(_:)))
      control.segmentDistribution = .fillEqually
      control.selectedSegment = ui == .gui ? 0 : 1
      control.setAccessibilityLabel(String(ui: "界面"))
      control.translatesAutoresizingMaskIntoConstraints = false
      self.control = control
      // As wide as the menu (a view item is resized with it when its width is flexible).
      let box = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 32))
      box.autoresizingMask = [.width]
      box.addSubview(control)
      NSLayoutConstraint.activate([
        control.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
        control.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
        control.centerYAnchor.constraint(equalTo: box.centerYAnchor),
      ])
      return box
    }

    /// Greys, explains and marks ⌘T on the rows for the segment's 界面.
    func apply() {
      let rows = NewTabMenu.rows(current: current, currentUi: currentUi, ui: ui, agents: agents).flatMap { $0 }
      for (item, row) in zip(items, rows) {
        item.isEnabled = row.enabled
        item.toolTip = row.reason
        item.keyEquivalent = row.shortcut ? "t" : ""
        item.keyEquivalentModifierMask = row.shortcut ? [.command] : []
      }
    }

    @objc func switched(_ sender: NSSegmentedControl) {
      ui = sender.selectedSegment == 0 ? .gui : .cli
      apply()
    }

    @objc func pick(_ item: NSMenuItem) {
      guard let raw = item.representedObject as? String, let kind = AgentKind(rawValue: raw) else { return }
      start(kind, kind == .shell ? nil : ui)
    }
  }
}
