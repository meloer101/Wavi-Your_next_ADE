// The secondary windows on screen (PRD F20 · 多窗口; the Electron app's src/main/secondary-windows.ts and
// src/renderer/app-shell/secondary-windows.tsx): a SwiftUI window per AppWindows record, opened by its key, drawing
// MainWindow over that window's panes. WindowTracker ties every window, the main one included, to the model: which
// window has the keyboard, its NSWindow (a session dragged out of another window is released over it), the content
// size a drag leaves, and for a secondary window its saved frame (put back when it opens, checked against the displays
// there are now, full screen again when it was), its moves and resizes, and its red button (AppWindows.close: the
// sessions keep running).
import AppKit
import SwiftUI
import WaviKit

/// Ties a window to AppWindows; put behind the window's content.
struct WindowTracker: NSViewRepresentable {
  let key: String
  let windows: AppWindows
  let panes: PaneLayout

  func makeNSView(context: Context) -> NSView {
    let view = TrackerView()
    view.key = key
    view.windows = windows
    view.panes = panes
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {}
}

private final class TrackerView: NSView {
  var key = AppWindows.main
  weak var windows: AppWindows?
  weak var panes: PaneLayout?
  private var observers: [NSObjectProtocol] = []
  /// The frame outside full screen (what is saved).
  private var normal: NSRect?
  private var pendingSave: DispatchWorkItem?

  private var secondary: Bool { key != AppWindows.main }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard observers.isEmpty, let window else { return }
    if secondary { window.identifier = NSUserInterfaceItemIdentifier(AppWindows.identifier(key)) }
    windows?.noteWindow(key, window)
    observe(window)
    noteSize(window)
    if window.isKeyWindow { windows?.keyWindow = key }
    // After SwiftUI has given the window its default frame.
    if secondary {
      DispatchQueue.main.async { [weak self] in
        guard let self, let window = self.window else { return }
        self.place(window)
      }
    }
  }

  /// The saved frame back: where it was when enough of it is still on a display (secondary-windows.ts runs it through
  /// `sanitizeWindowState`), else its size, centred; full screen again.
  private func place(_ window: NSWindow) {
    guard let record = windows?.record(key) else { return }
    if let bounds = record.bounds {
      let frame = WindowGeometry.appKit(bounds)
      let saved = WindowRect(x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height)
      let areas = NSScreen.screens.map { WindowCoordinates.electron($0.visibleFrame) }
      if WindowState.reachable(saved, workAreas: areas) {
        window.setFrame(frame, display: true)
      } else {
        window.setFrame(NSRect(origin: window.frame.origin, size: frame.size), display: true)
        window.center()
      }
    }
    normal = window.frame
    if record.fullScreen, !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
    window.makeKeyAndOrderFront(nil)
  }

  private func observe(_ window: NSWindow) {
    let center = NotificationCenter.default
    func on(_ name: Notification.Name, _ action: @escaping @MainActor (TrackerView) -> Void) {
      observers.append(
        center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated {
            guard let self else { return }
            action(self)
          }
        })
    }
    on(NSWindow.didBecomeKeyNotification) { $0.windows?.keyWindow = $0.key }
    on(NSWindow.didResizeNotification) { view in
      if let window = view.window { view.noteSize(window) }
      view.frameChanged()
    }
    on(NSWindow.didMoveNotification) { $0.frameChanged() }
    on(NSWindow.didEnterFullScreenNotification) { $0.frameChanged() }
    on(NSWindow.didExitFullScreenNotification) { $0.frameChanged() }
    on(NSWindow.willCloseNotification) { view in
      guard view.secondary else { return }
      view.pendingSave?.cancel()
      view.windows?.close(view.key)
    }
  }

  /// The content size a session dragged past leaves the window (PaneLayout.windowSize).
  private func noteSize(_ window: NSWindow) {
    panes?.windowSize = window.contentView?.bounds.size ?? window.frame.size
  }

  /// A secondary window's frame is saved once moves and resizes settle (300 ms).
  private func frameChanged() {
    guard secondary, let window else { return }
    let fullScreen = window.styleMask.contains(.fullScreen)
    if !fullScreen { normal = window.frame }
    pendingSave?.cancel()
    let save = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.windows?.noteFrame(
          self.key, bounds: self.normal.map(WindowGeometry.electron), fullScreen: fullScreen)
      }
    }
    pendingSave = save
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: save)
  }

  isolated deinit {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
  }
}

/// The scene of the secondary windows (WaviMacApp): opened with `openWindow(id: SecondaryScene.id, value: key)`.
enum SecondaryScene {
  static let id = "secondary"
}
