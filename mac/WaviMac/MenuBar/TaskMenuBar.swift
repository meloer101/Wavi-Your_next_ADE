// The menu bar's 任务 (PRD v1.371, docs/prd/2026-12-20-design-task-list-notebook.md, Figma 167D): an NSStatusItem
// (SF Symbol `checklist`) that opens the task panel under it, from any app. The panel is a non-activating NSPanel, not
// an NSPopover: it becomes the key window without bringing Wavi forward, so the text takes the keyboard while another
// app stays active (a popover's window only takes key status in the active app, and activating Wavi would raise its
// main window over the app being used). It closes when it loses the keyboard (a click elsewhere), on Esc, and when
// the status item is clicked again.
import AppKit
import SwiftUI
import WaviCore
import WaviKit

@MainActor
final class TaskMenuBar: NSObject {
  /// The one status item of the app (nil until installed; never in the preview).
  private(set) static var shared: TaskMenuBar?

  let item: NSStatusItem
  let panel: TaskMenuPanel
  let state: TaskPanelState
  /// When the panel last closed: a click on the status item that took the keyboard from it closes it, not reopens it.
  private var closedAt = Date.distantPast

  static let width: CGFloat = 380

  /// Installs the status item once, at launch.
  static func install(store: WorkspaceStore, guis: GuiSessions) {
    guard shared == nil else { return }
    shared = TaskMenuBar(store: store, guis: guis)
  }

  private init(store: WorkspaceStore, guis: GuiSessions) {
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    state = TaskPanelState(store: store, guis: guis)
    panel = TaskMenuPanel()
    super.init()
    if let button = item.button {
      button.image = NSImage(systemSymbolName: "checklist", accessibilityDescription: String(ui: "任务"))
      button.target = self
      button.action = #selector(toggle)
    }
    item.autosaveName = "app.wavi.tasks"
    state.close = { [weak self] in self?.close() }
    let host = NSHostingView(rootView: TaskPanelView(state: state))
    host.sizingOptions = [.intrinsicContentSize]
    panel.contentView = host
    panel.onResign = { [weak self] in self?.close() }
    Task { await TaskBoardModel.shared.open(userData: AppProfile.dir) }
  }

  @objc func toggle() {
    if panel.isVisible {
      close()
    } else if Date().timeIntervalSince(closedAt) > 0.3 {
      open()
    }
  }

  /// Under the status item, its right edge kept on the screen; the text has the keyboard.
  func open() {
    state.opened()
    let size = panel.contentView?.fittingSize ?? CGSize(width: Self.width, height: 200)
    if let button = item.button, let window = button.window {
      let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
      let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? .zero
      let x = min(max(anchor.midX - size.width / 2, screen.minX + 8), screen.maxX - size.width - 8)
      panel.top = anchor.minY - 6
      panel.setFrame(
        NSRect(x: x, y: anchor.minY - 6 - size.height, width: size.width, height: size.height), display: true)
    }
    panel.orderFrontRegardless()
    panel.makeKey()
    focusText()
  }

  func close() {
    guard panel.isVisible else { return }
    closedAt = Date()
    state.closed()
    panel.orderOut(nil)
  }

  /// The text view takes the keyboard (the panel keeps its view between openings).
  func focusText() {
    func find(_ view: NSView) -> NSTextView? {
      if let text = view as? NSTextView, text.identifier?.rawValue == TaskPanelView.fieldId { return text }
      return view.subviews.lazy.compactMap(find).first
    }
    if let view = panel.contentView.flatMap(find) { panel.makeFirstResponder(view) }
  }
}

/// The panel's window: borderless, non-activating, over other apps' windows, on whichever Space is in front.
final class TaskMenuPanel: NSPanel {
  /// Its top edge under the status item: the panel grows and shrinks downwards from it.
  var top: CGFloat?
  var onResign: (() -> Void)?

  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: TaskMenuBar.width, height: 200),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    isFloatingPanel = true
    level = .statusBar
    hidesOnDeactivate = false
    isMovable = false
    isReleasedWhenClosed = false
    backgroundColor = .clear
    isOpaque = false
    // No window shadow: AppKit draws it, with a hairline, around the window's square frame, since the glass's
    // backdrop leaves no alpha to trace; the rounded glass is the panel's only edge (as the … column, MoreBar).
    hasShadow = false
    animationBehavior = .utilityWindow
    collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
  }

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  override func setFrame(_ frameRect: NSRect, display flag: Bool) {
    var frame = frameRect
    if let top { frame.origin.y = top - frame.height }
    super.setFrame(frame, display: flag)
  }

  override func resignKey() {
    super.resignKey()
    // A menu of the panel's pills takes no key status; anything else that takes it closes the panel.
    DispatchQueue.main.async { [weak self] in
      guard let self, self.isVisible, !self.isKeyWindow else { return }
      if NSApp.keyWindow?.parent === self || NSApp.keyWindow is TaskMenuPanel { return }
      self.onResign?()
    }
  }
}
