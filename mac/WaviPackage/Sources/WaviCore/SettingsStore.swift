// `<userData>/settings.json`, as src/main/settings-file.ts and settings.ts keep it: a file that is not a JSON object
// is moved to `settings.json.bad-<ms>` before the defaults are used; writes go through `.tmp` and a rename, one at a
// time, and a run of failures is reported once; a patch that changes nothing writes nothing. From settings.ts:
// `getSettings` (`settings()`) and `updateSettings` (`update`); its `onSettingsChange` listeners, the windows' broadcast,
// the IPC handlers and the 设置没有保存 notification (`onError`) are the app's.
import Foundation
import WaviKit

public actor SettingsStore {
  public let path: String
  private let now: @Sendable () -> Double
  private let log: @Sendable (String, (any Error)?) -> Void
  /// Told the first failure of a run (the app shows 设置没有保存 once).
  private let onError: @Sendable (any Error) -> Void
  private var current: AppSettings?
  private var failing = false

  public init(
    path: String, now: @escaping @Sendable () -> Double = WallClock.milliseconds,
    log: @escaping @Sendable (String, (any Error)?) -> Void = { message, error in
      print("[settings] \(message)", error.map { "\($0)" } ?? "")
    },
    onError: @escaping @Sendable (any Error) -> Void = { _ in }
  ) {
    self.path = path
    self.now = now
    self.log = log
    self.onError = onError
  }

  /// The settings, read from disk the first time.
  public func settings() -> AppSettings {
    if let current { return current }
    let loaded = load()
    current = loaded
    return loaded
  }

  /// Applies a (possibly untrusted) patch; a change is written before this returns. No-op patches write nothing.
  @discardableResult
  public func update(_ patch: OrderedJSON) -> AppSettings {
    let previous = settings()
    let next = previous.applying(patch)
    if next.fileText == previous.fileText { return previous }
    current = next
    write(next)
    return next
  }

  private func load() -> AppSettings {
    let text: String
    do {
      guard let read = try AtomicFile.read(path) else { return AppSettings.sanitize(nil) }
      text = read
    } catch {
      log("could not read \(path); using defaults", error)
      return AppSettings.sanitize(nil)
    }
    if let raw = OrderedJSON.parse(text), raw.object != nil { return AppSettings.sanitize(raw) }
    let backupPath = "\(path).bad-\(OrderedJSON.number(now()).stringify())"
    do {
      try AtomicFile.rename(from: path, to: backupPath)
      log("\(path) is not valid settings JSON; moved it to \(backupPath) and using defaults", nil)
    } catch {
      log("\(path) is not valid settings JSON and could not be backed up; using defaults", error)
    }
    return AppSettings.sanitize(nil)
  }

  private func write(_ settings: AppSettings) {
    do {
      // Electron created the profile directory before settings were saved; nothing does that for the native app.
      try AtomicFile.makeParent(of: path)
      try AtomicFile.write(settings.fileText, to: path)
      failing = false
    } catch {
      log("could not save \(path)", error)
      if !failing { onError(error) }
      failing = true
    }
  }
}
