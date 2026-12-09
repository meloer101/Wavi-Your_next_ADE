// The profile directory (userData: workspace, settings, snapshots, the pty daemon's socket), as src/main/profile.ts
// picks it (PRD §6.21 「不变」: the same directory). Release builds use `<appData>/Wavi`, dev runs `<appData>/Wavi Dev`,
// `TR_USER_DATA_DIR` overrides both (e2e). Until v0.1.x the app was "Terminal Reborn": its profile moves to Wavi on the
// first launch that finds nothing still running from it.
import Foundation
import WaviKit

public enum Profile {
  public static let legacyName = "Terminal Reborn"

  public struct Plan: Equatable, Sendable {
    public var dir: String
    /// Rename this directory to `dir` first.
    public var migrateFrom: String?
  }

  /// `~/Library/Application Support`, Electron's `appData` on macOS.
  public static var appData: String {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path
  }

  public static func plan(
    appData: String, name: String, packaged: Bool, override: String?, exists: (String) -> Bool,
    inUse: (String) -> Bool
  ) -> Plan {
    if let override, !override.isEmpty { return Plan(dir: override) }
    let base = URL(fileURLWithPath: appData)
    if !packaged { return Plan(dir: base.appendingPathComponent("\(name) Dev").path) }
    let dir = base.appendingPathComponent(name).path
    let legacy = base.appendingPathComponent(legacyName).path
    if name == legacyName || exists(dir) || !exists(legacy) { return Plan(dir: dir) }
    if inUse(legacy) { return Plan(dir: legacy) }
    return Plan(dir: dir, migrateFrom: legacy)
  }

  /// `daemon/daemon.json`: `{ pid, ... }`.
  public static func pid(daemonRecord text: String) -> Int32? {
    guard let pid = OrderedJSON.parse(text)?["pid"]?.number, pid > 0, pid.rounded() == pid, pid <= Double(Int32.max)
    else { return nil }
    return Int32(pid)
  }

  /// Chromium's `SingletonLock` symlink points at `<hostname>-<pid>`.
  public static func pid(singletonLock target: String) -> Int32? {
    guard let dash = target.lastIndex(of: "-") else { return nil }
    let digits = target[target.index(after: dash)...]
    guard !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber), let pid = Int32(digits), pid > 0
    else { return nil }
    return pid
  }

  /// Something still runs from this profile: its pty daemon or an app instance.
  public static func inUse(_ dir: String) -> Bool {
    let base = URL(fileURLWithPath: dir)
    let daemon = (try? String(contentsOf: base.appendingPathComponent("daemon/daemon.json"), encoding: .utf8))
      .flatMap { pid(daemonRecord: $0) }
    let app =
      (try? FileManager.default.destinationOfSymbolicLink(atPath: base.appendingPathComponent("SingletonLock").path))
      .flatMap { pid(singletonLock: $0) }
    return alive(daemon) || alive(app)
  }

  static func alive(_ pid: Int32?) -> Bool {
    guard let pid, pid != getpid() else { return false }
    return kill(pid, 0) == 0 || errno == EPERM
  }

  /// Picks (and if needed migrates) the profile directory. Call before anything reads userData.
  public static func select(name: String, packaged: Bool) -> String {
    let plan = plan(
      appData: appData, name: name, packaged: packaged,
      override: ProcessInfo.processInfo.environment["TR_USER_DATA_DIR"],
      exists: { FileManager.default.fileExists(atPath: $0) }, inUse: inUse)
    guard let from = plan.migrateFrom else { return plan.dir }
    do {
      try AtomicFile.rename(from: from, to: plan.dir)
      return plan.dir
    } catch {
      print("[main] could not move the old profile; using it in place this run:", error)
      return from
    }
  }
}
