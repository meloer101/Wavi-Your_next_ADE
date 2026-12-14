// The simulator's system side on real processes, never a real simulator: a fake `xcrun` / `xcode-select` (shell
// scripts in a temp folder, injected as the program paths). Covers SimulatorDevices (devices.ts, and serve-sim's
// repair-input) and RememberedDevice (remembered.ts).
import Foundation
import Testing
import WaviKit

@testable import WaviCore

private let udid = "D08CB4F0-C5A9-47B3-B65E-B395108FF267"

private func tempDir() throws -> String {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("tr-sim-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url.resolvingSymlinksInPath().path
}

private func script(_ path: String, _ body: String) throws {
  try ("#!/bin/sh\n" + body + "\n").write(toFile: path, atomically: true, encoding: .utf8)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
}

@Suite(.serialized) struct SimulatorProcessTests {
  @Test func listsBootsAndChecksTheDeviceHubWithAFakeXcrun() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let listing =
      #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-3":[{"udid":"\#(udid)","name":"iPhone 17 Pro","state":"Booted"}]}}"#
    try listing.write(toFile: dir + "/listing.json", atomically: true, encoding: .utf8)
    try script(dir + "/xcode-select", #"echo /Applications/Xcode.app/Contents/Developer"#)
    try script(dir + "/no-xcode-select", "exit 2")
    try script(
      dir + "/xcrun",
      #"""
      echo "$*" >> "\#(dir)/calls"
      case "$*" in
        "simctl list devices available -j") cat "\#(dir)/listing.json" ;;
        "simctl bootstatus "*" -b") exit "${BOOT_EXIT:-0}" ;;
        "simctl spawn "*" notifyutil -g com.apple.coredevice.dtuhidd.active") printf '  com.apple.coredevice.dtuhidd.active %s\n' "${HUB:-0}" ;;
        *) exit 9 ;;
      esac
      """#)
    let env = ["PATH": "/usr/bin:/bin"]
    let devices = SimulatorDevices(xcrun: dir + "/xcrun", xcodeSelect: dir + "/xcode-select", env: env)
    #expect(try await devices.list() == Simulator.parseSimctlDevices(OrderedJSON.parse(listing)))
    try await devices.boot(udid)
    #expect(await devices.deviceHubHoldsInput(udid) == false)
    let blocked = SimulatorDevices(
      xcrun: dir + "/xcrun", xcodeSelect: dir + "/xcode-select", env: env.merging(["HUB": "1"]) { $1 })
    #expect(await blocked.deviceHubHoldsInput(udid) == true)
    let calls = try String(contentsOfFile: dir + "/calls", encoding: .utf8)
    #expect(
      calls == """
        simctl list devices available -j
        simctl bootstatus \(udid) -b
        simctl spawn \(udid) notifyutil -g com.apple.coredevice.dtuhidd.active
        simctl spawn \(udid) notifyutil -g com.apple.coredevice.dtuhidd.active

        """)

    let noXcode = SimulatorDevices(xcrun: dir + "/xcrun", xcodeSelect: dir + "/no-xcode-select", env: env)
    #expect(try await noXcode.list() == nil)
    let failingBoot = SimulatorDevices(
      xcrun: dir + "/xcrun", xcodeSelect: dir + "/xcode-select", env: env.merging(["BOOT_EXIT": "1"]) { $1 })
    await #expect(throws: SimulatorError.self) { try await failingBoot.boot(udid) }
    try "not json".write(toFile: dir + "/listing.json", atomically: true, encoding: .utf8)
    await #expect(throws: SimulatorError.self) { try await devices.list() }
    let noXcrun = SimulatorDevices(xcrun: dir + "/missing", xcodeSelect: dir + "/xcode-select", env: env)
    #expect(await noXcrun.deviceHubHoldsInput(udid) == false)
  }

  @Test func repairInputClearsDeviceHubsFlagThenRestartsBackboardd() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    try script(
      dir + "/xcrun",
      #"""
      echo "$*" >> "\#(dir)/calls"
      case "$*" in
        "simctl spawn "*" notifyutil -g com.apple.coredevice.dtuhidd.active") printf 'com.apple.coredevice.dtuhidd.active %s\n' "${HUB:-0}" ;;
        "simctl spawn "*" notifyutil -s com.apple.coredevice.dtuhidd.active 0") exit 0 ;;
        "simctl spawn "*" launchctl kickstart -k system/com.apple.backboardd") exit "${KICK_EXIT:-0}" ;;
        *) exit 9 ;;
      esac
      """#)
    func devices(_ extra: [String: String]) -> SimulatorDevices {
      SimulatorDevices(
        xcrun: dir + "/xcrun", xcodeSelect: "/usr/bin/true", env: ["PATH": "/usr/bin:/bin"].merging(extra) { $1 })
    }
    func calls() throws -> String {
      defer { try? FileManager.default.removeItem(atPath: dir + "/calls") }
      return try String(contentsOfFile: dir + "/calls", encoding: .utf8)
    }
    // Not held: nothing to repair, and the CLI exits 0.
    #expect(await devices([:]).repairInput(udid))
    #expect(try calls() == "simctl spawn \(udid) notifyutil -g com.apple.coredevice.dtuhidd.active\n")
    // Held: the flag is cleared before backboardd restarts.
    #expect(await devices(["HUB": "1"]).repairInput(udid))
    #expect(
      try calls() == """
        simctl spawn \(udid) notifyutil -g com.apple.coredevice.dtuhidd.active
        simctl spawn \(udid) notifyutil -s com.apple.coredevice.dtuhidd.active 0
        simctl spawn \(udid) launchctl kickstart -k system/com.apple.backboardd

        """)
    #expect(await devices(["HUB": "1", "KICK_EXIT": "1"]).repairInput(udid) == false)
    #expect(await SimulatorDevices(xcrun: dir + "/missing", env: ["PATH": "/usr/bin:/bin"]).repairInput(udid) == false)
  }

  @Test func remembersTheLastDeviceInSimulatorJson() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let path = dir + "/profile/simulator.json"
    #expect(RememberedDevice(path: path).get() == nil)
    RememberedDevice(path: path).set(udid)
    #expect(try String(contentsOfFile: path, encoding: .utf8) == #"{"lastUdid":"\#(udid)"}"#)
    #expect(RememberedDevice(path: path).get() == udid)
    try "{broken".write(toFile: path, atomically: true, encoding: .utf8)
    #expect(RememberedDevice(path: path).get() == nil)
    try #"{"lastUdid":"../x"}"#.write(toFile: path, atomically: true, encoding: .utf8)
    #expect(RememberedDevice(path: path).get() == nil)
    // A folder in the way: the write fails, logged, and the device is still remembered for this run.
    try "file".write(toFile: dir + "/blocked", atomically: true, encoding: .utf8)
    let logs = Lines()
    let blocked = RememberedDevice(path: dir + "/blocked/simulator.json") { logs.add($0) }
    blocked.set(udid)
    #expect(blocked.get() == udid)
    #expect(logs.all.count == 1)
  }
}

/// Lines collected from another thread.
final class Lines: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []

  var all: [String] { lock.withLock { lines } }
  func add(_ line: String) { lock.withLock { lines.append(line) } }
}
