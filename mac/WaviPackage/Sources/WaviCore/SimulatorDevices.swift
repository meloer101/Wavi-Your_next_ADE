// Xcode's simulators through `xcrun simctl` (PRD F17 · iOS 模拟器), the port of src/main/simulator/devices.ts: list,
// boot, and the Device Hub input check; and serve-sim's repair of that input. The program paths are injectable (tests
// use fakes); the defaults are the TS's.
import Foundation
import WaviKit

/// A failure of the simulator's system work, with the message the TS's Error would carry.
public struct SimulatorError: Error, Sendable, Equatable, CustomStringConvertible {
  public var message: String

  public init(_ message: String) { self.message = message }

  public var description: String { message }

  /// `error instanceof Error ? error.message : String(error)`.
  static func message(of error: any Error) -> String {
    (error as? SimulatorError)?.message ?? String(describing: error)
  }
}

public struct SimulatorDevices: Sendable {
  /// A cold boot of a new simulator can take a minute or two on a busy Mac.
  static let bootTimeoutMs = 240_000
  static let deviceHubKey = "com.apple.coredevice.dtuhidd.active"

  public var xcrun: String
  public var xcodeSelect: String
  /// The programs' environment (Node's execFile passes the app's).
  public var env: [String: String]

  public init(
    xcrun: String = "/usr/bin/xcrun", xcodeSelect: String = "/usr/bin/xcode-select",
    env: [String: String] = AppEnvironment.current()
  ) {
    self.xcrun = xcrun
    self.xcodeSelect = xcodeSelect
    self.env = env
  }

  /// execFile: stdout, or a throw for a program that failed, timed out or printed more than 16 MiB.
  private func run(_ program: String, _ args: [String], timeoutMs: Int) async throws -> String {
    let ran = await ProcessRunner.run(
      program, args,
      RunOptions(
        cwd: FileManager.default.currentDirectoryPath, env: env, timeoutMs: timeoutMs, maxStdout: 16 * 1024 * 1024,
        lang: .en))
    guard ran.code == 0 else {
      throw SimulatorError("Command failed: \(([program] + args).joined(separator: " "))\n\(ran.stderr)")
    }
    return ran.stdout
  }

  /// The available iOS simulators; nil when there is no Xcode to ask. `xcode-select -p` goes first: with no developer
  /// tools at all, /usr/bin/xcrun would put up the system's "install the command line tools" dialog every time. With
  /// Xcode there, a failing or unreadable `simctl list` throws (it is no sign of a missing Xcode).
  public func list() async throws -> [SimRuntimeGroup]? {
    do {
      _ = try await run(xcodeSelect, ["-p"], timeoutMs: 5_000)
    } catch {
      return nil
    }
    let out = try await run(xcrun, ["simctl", "list", "devices", "available", "-j"], timeoutMs: 20_000)
    guard let json = OrderedJSON.parse(out) else { throw SimulatorError("simctl list printed no JSON") }
    return Simulator.parseSimctlDevices(json)
  }

  /// Boots the device (when it is not booted) and returns once it has finished booting. Never shuts one down.
  public func boot(_ udid: String) async throws {
    _ = try await run(xcrun, ["simctl", "bootstatus", udid, "-b"], timeoutMs: Self.bootTimeoutMs)
  }

  /// Whether Xcode 27's Device Hub holds the device's input (taps and keys do not reach it): the guest's
  /// `com.apple.coredevice.dtuhidd.active` flag. False when the runtime does not publish the flag (Xcode 26 and older).
  public func deviceHubHoldsInput(_ udid: String) async -> Bool {
    guard
      let out = try? await run(
        xcrun, ["simctl", "spawn", udid, "notifyutil", "-g", Self.deviceHubKey], timeoutMs: 5_000)
    else { return false }
    return out.jsTrimmed == "\(Self.deviceHubKey) 1"
  }

  /// 修复输入, serve-sim 0.1.49's `repair-input` (src/device-hub-input.ts `repairDeviceHubInput`, Apache-2.0): when
  /// Device Hub holds the input, clears the guest's flag, then restarts backboardd (which closes running apps), in that
  /// order so the new backboardd starts with the flag clear. True when it ran (also when there was nothing to repair, as
  /// the CLI exits 0 then); false when a command failed.
  public func repairInput(_ udid: String) async -> Bool {
    let spawn = ["simctl", "spawn", udid]
    do {
      let out = try await run(xcrun, spawn + ["notifyutil", "-g", Self.deviceHubKey], timeoutMs: 5_000)
      guard out.jsTrimmed == "\(Self.deviceHubKey) 1" else { return true }
      _ = try await run(xcrun, spawn + ["notifyutil", "-s", Self.deviceHubKey, "0"], timeoutMs: 5_000)
      _ = try await run(
        xcrun, spawn + ["launchctl", "kickstart", "-k", "system/com.apple.backboardd"], timeoutMs: 5_000)
      return true
    } catch {
      return false
    }
  }
}
