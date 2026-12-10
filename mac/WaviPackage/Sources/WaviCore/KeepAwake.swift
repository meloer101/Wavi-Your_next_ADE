// Keeps the Mac from idle-sleeping while Wavi runs (src/main/keep-awake.ts, PRD v1.238 设置 · 自动化 · 电源; PRD §6.21):
// an IOKit PreventUserIdleSystemSleep assertion, what Electron's `powerSaveBlocker.start('prevent-app-suspension')`
// takes. The display may still sleep, and it does not stop lid-close sleep on battery. The app calls `set` with
// `settings.keepAwake` at launch and on every settings change, and `set(false)` when it quits.
import Foundation
import IOKit.pwr_mgt
import Synchronization

/// Starts and stops one blocker (`BlockerApi`); `start` gives nil when none could be taken.
public struct PowerBlocker: Sendable {
  public var start: @Sendable () -> UInt32?
  public var stop: @Sendable (UInt32) -> Void

  public init(start: @escaping @Sendable () -> UInt32?, stop: @escaping @Sendable (UInt32) -> Void) {
    self.start = start
    self.stop = stop
  }

  /// The assertion's name, shown by `pmset -g assertions`.
  public static let assertionName = "Wavi keeps the Mac awake"

  /// `IOPMAssertionCreateWithName(PreventUserIdleSystemSleep)` / `IOPMAssertionRelease`.
  public static let preventIdleSleep = PowerBlocker(
    start: {
      var id: IOPMAssertionID = 0
      let result = IOPMAssertionCreateWithName(
        kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
        assertionName as CFString, &id)
      return result == kIOReturnSuccess ? id : nil
    },
    stop: { id in _ = IOPMAssertionRelease(id) })
}

/// `createKeepAwake`: holds at most one blocker; `set(true)` twice starts once, `set(false)` without one does nothing.
public final class KeepAwake: Sendable {
  private let blocker: PowerBlocker
  private let id = Mutex<UInt32?>(nil)

  public init(_ blocker: PowerBlocker = .preventIdleSleep) { self.blocker = blocker }

  public func set(_ on: Bool) {
    id.withLock { id in
      if on && id == nil {
        id = blocker.start()
      } else if !on, let held = id {
        blocker.stop(held)
        id = nil
      }
    }
  }

  /// Whether a blocker is held.
  public var isOn: Bool { id.withLock { $0 != nil } }
}
