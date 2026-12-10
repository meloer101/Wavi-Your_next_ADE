// `<userData>/window-state.json` (phase 2 · A12): the file half of src/main/window-state.ts. Read when the main window
// is made (the rule is WaviKit's `WindowState`), written through `.tmp` and a rename after moves and resizes settle
// (500 ms) and at once on close. Listening to the NSWindow (move, resize, zoom, full screen, close), reading its
// frame and the screens' visible frames, and applying maximized / full screen are the app's.
import Foundation
import WaviKit

public struct WindowStateFile: Sendable {
  public let path: String
  private let log: @Sendable (String, (any Error)?) -> Void

  public init(
    userData: String,
    log: @escaping @Sendable (String, (any Error)?) -> Void = { message, error in
      print("[window-state] \(message)", error.map { "\($0)" } ?? "")
    }
  ) {
    path = (userData as NSString).appendingPathComponent("window-state.json")
    self.log = log
  }

  /// `restoreBounds`: the saved state checked against `workAreas`, or `defaults` when there is none or it is unusable.
  public func restore(
    defaults: (width: Double, height: Double), workAreas: [WindowRect], minWidth: Double, minHeight: Double
  ) -> RestoredWindowState {
    let raw = (try? AtomicFile.read(path)).flatMap { $0 }.flatMap(OrderedJSON.parse)
    return WindowState.restore(
      raw, defaults: defaults, workAreas: workAreas, minWidth: minWidth, minHeight: minHeight)
  }

  /// Writes the state; a failure is logged, never thrown (the window goes on).
  public func write(_ state: SavedWindowState) {
    do {
      try AtomicFile.makeParent(of: path)
      try AtomicFile.write(state.fileText, to: path)
    } catch {
      log("could not save window bounds", error)
    }
  }
}

/// `saveBounds`'s timer: `schedule()` on each move / resize / zoom / full-screen change writes once they settle
/// (`WindowState.saveDelayMs`), `saveNow()` on close writes at once. `current` reads the window (nil once it is gone).
@MainActor
public final class WindowStateSaver {
  private let file: WindowStateFile
  private let delay: Duration
  private let current: @MainActor () -> SavedWindowState?
  private var timer: Task<Void, Never>?

  public init(
    file: WindowStateFile, delay: Duration = .milliseconds(WindowState.saveDelayMs),
    current: @escaping @MainActor () -> SavedWindowState?
  ) {
    self.file = file
    self.delay = delay
    self.current = current
  }

  /// A save after the delay, unless one is already waiting (later changes ride on it, as the TS's `timer ??=`).
  public func schedule() {
    guard timer == nil else { return }
    let delay = self.delay
    timer = Task { [weak self] in
      try? await Task.sleep(for: delay)
      if Task.isCancelled { return }
      self?.saveNow()
    }
  }

  /// Writes the window's state now; a waiting save is dropped.
  public func saveNow() {
    timer?.cancel()
    timer = nil
    guard let state = current() else { return }
    file.write(state)
  }
}
