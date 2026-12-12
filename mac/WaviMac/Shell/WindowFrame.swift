// The main window's position and size between runs (src/main/window-state.ts, PRD §6.21 · N4 P2): restored when the
// window first appears (WaviKit's `WindowState` checks it against the displays there are now), saved 500 ms after moves
// and resizes settle and at once on close and quit (WaviCore's `WindowStateSaver`). `<profile>/window-state.json` keeps
// Electron's coordinates (origin at the primary display's top-left), so the file means the same to either app. Zoomed
// and full screen are saved as such, with the last frame the window had outside them.
import AppKit
import SwiftUI
import WaviCore
import WaviKit

struct WindowFrameKeeper: NSViewRepresentable {
  /// Off in the preview: its snapshots are taken at the default size.
  let enabled: Bool

  func makeNSView(context: Context) -> NSView {
    let view = KeeperView()
    view.enabled = enabled
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {}
}

private final class KeeperView: NSView {
  /// `restoreBounds`'s defaults and limits (src/main/windows.ts).
  static let defaults = (width: 1440.0, height: 900.0)
  static let minSize = (width: 960.0, height: 600.0)

  var enabled = true
  private var saver: WindowStateSaver?
  /// The frame outside zoom and full screen (Electron's `getNormalBounds`).
  private var normal: NSRect?
  private var observers: [NSObjectProtocol] = []

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard enabled, saver == nil, let window else { return }
    let file = WindowStateFile(userData: AppProfile.dir)
    saver = WindowStateSaver(file: file) { [weak self] in self?.current() }
    // After SwiftUI has given the window its default frame.
    DispatchQueue.main.async { [weak self] in
      guard let self, let window = self.window else { return }
      restore(file, window)
      observe(window)
    }
  }

  private func restore(_ file: WindowStateFile, _ window: NSWindow) {
    let state = file.restore(
      defaults: Self.defaults, workAreas: NSScreen.screens.map { WindowCoordinates.electron($0.visibleFrame) },
      minWidth: Self.minSize.width, minHeight: Self.minSize.height)
    if let x = state.x, let y = state.y {
      window.setFrame(
        WindowCoordinates.appKit(WindowRect(x: x, y: y, width: state.width, height: state.height)), display: true)
    } else if window.frame.width != state.width || window.frame.height != state.height {
      // No position that is still on a display: the size, centred as a new window is.
      window.setFrame(
        NSRect(origin: window.frame.origin, size: NSSize(width: state.width, height: state.height)), display: true)
      window.center()
    }
    normal = window.frame
    if state.fullScreen {
      window.toggleFullScreen(nil)
    } else if state.maximized, !window.isZoomed {
      window.zoom(nil)
    }
  }

  private func observe(_ window: NSWindow) {
    let center = NotificationCenter.default
    let changes: [Notification.Name] = [
      NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
      NSWindow.didExitFullScreenNotification,
    ]
    for name in changes {
      observers.append(
        center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.changed() }
        })
    }
    for (name, object) in [
      (NSWindow.willCloseNotification, window as AnyObject), (NSApplication.willTerminateNotification, NSApp),
    ] {
      observers.append(
        center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.saver?.saveNow() }
        })
    }
  }

  private func changed() {
    if let window, let frame = Self.normalFrame(window) { normal = frame }
    saver?.schedule()
  }

  private func current() -> SavedWindowState? {
    guard let window else { return nil }
    let fullScreen = window.styleMask.contains(.fullScreen)
    let zoomed = !fullScreen && window.isZoomed
    if let frame = Self.normalFrame(window) { normal = frame }
    return SavedWindowState(
      bounds: WindowCoordinates.electron(normal ?? window.frame), maximized: zoomed, fullScreen: fullScreen)
  }

  /// The window's frame when it is neither zoomed nor full screen.
  private static func normalFrame(_ window: NSWindow) -> NSRect? {
    guard !window.styleMask.contains(.fullScreen), !window.isZoomed else { return nil }
    return window.frame
  }

  isolated deinit {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
  }
}

/// Electron's screen coordinates (origin at the primary display's top-left, y down) and AppKit's (its bottom-left, y
/// up), as window-state.json keeps the former.
enum WindowCoordinates {
  /// The primary display's height.
  private static var primaryHeight: Double { Double(NSScreen.screens.first?.frame.height ?? 0) }

  static func electron(_ rect: NSRect) -> WindowRect {
    WindowRect(
      x: Double(rect.minX), y: primaryHeight - Double(rect.maxY), width: Double(rect.width),
      height: Double(rect.height))
  }

  static func appKit(_ rect: WindowRect) -> NSRect {
    NSRect(x: rect.x, y: primaryHeight - rect.y - rect.height, width: rect.width, height: rect.height)
  }
}
