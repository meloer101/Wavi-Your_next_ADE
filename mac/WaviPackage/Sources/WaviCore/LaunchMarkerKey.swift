// The key the launch script's OSC 7771 marker tokens are derived from (AgentLaunch.markerToken): 32 random bytes in
// `<profile>/launch-marker-key`, readable by this user only, made on first use and kept, so a session launched by an
// earlier run of the app is recognised after a relaunch. Never handed to a session: only its derived token is. And
// what each session's launch was given (LaunchRecords).
import Foundation
import WaviKit

public enum LaunchMarkerKey {
  public static let fileName = "launch-marker-key"

  /// The profile's key, made now when there is no file; nil when it cannot be made, or when a file is there that is no
  /// key (never replaced: every live session's token comes from it).
  public static func load(profileDir: String) -> [UInt8]? {
    let path = (profileDir as NSString).appendingPathComponent(fileName)
    let text: String?
    do {
      text = try AtomicFile.read(path)
    } catch {
      print("[launch] could not read \(path):", error)
      return nil
    }
    if let text {
      guard let key = decode(text) else {
        print("[launch] \(path) is no key; launch markers go without one")
        return nil
      }
      return key
    }
    let key = [UInt8](RemoteCrypto.random(32))
    do {
      try AtomicFile.writePrivate(key.map { String(format: "%02x", $0) }.joined(), to: path)
    } catch {
      print("[launch] could not write \(path):", error)
      return nil
    }
    return key
  }

  /// 64 hex digits.
  static func decode(_ text: String) -> [UInt8]? {
    let hex = Array(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
    guard hex.count == 64 else { return nil }
    var bytes: [UInt8] = []
    for i in stride(from: 0, to: hex.count, by: 2) {
      guard let byte = UInt8(String(decoding: hex[i..<(i + 2)], as: UTF8.self), radix: 16) else { return nil }
      bytes.append(byte)
    }
    return bytes
  }
}

/// What each open session's last launch was given (`<profile>/launch-records.json`, 0600), so the next run of the app
/// knows it too: whether its marker carries a token (a session launched by an earlier build, or while there was no key,
/// has none and keeps being believed without one) and which Claude settings file it read (a merged copy of the user's
/// settings no open session reads is deleted, ClaudeFunctionSettings).
@MainActor
public final class LaunchRecords {
  public struct Record: Codable, Equatable, Sendable {
    public var signed: Bool
    public var settings: String?

    public init(signed: Bool, settings: String? = nil) {
      self.signed = signed
      self.settings = settings
    }
  }

  public static let fileName = "launch-records.json"
  private let path: String
  public private(set) var records: [String: Record] = [:]

  public init(profileDir: String) {
    path = (profileDir as NSString).appendingPathComponent(Self.fileName)
    if let data = FileManager.default.contents(atPath: path),
      let read = try? JSONDecoder().decode([String: Record].self, from: data)
    {
      records = read
    }
  }

  /// A launch is about to start in this session.
  public func launched(_ id: String, _ record: Record) {
    guard records[id] != record else { return }
    records[id] = record
    save()
  }

  /// The session was closed.
  public func forget(_ id: String) {
    guard records.removeValue(forKey: id) != nil else { return }
    save()
  }

  /// Its last launch signed the marker.
  public func signed(_ id: String) -> Bool { records[id]?.signed == true }

  /// The settings files open sessions were launched with.
  public var settingsInUse: Set<String> { Set(records.values.compactMap(\.settings)) }

  private func save() {
    do {
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      try AtomicFile.writePrivate(String(decoding: try encoder.encode(records), as: UTF8.self), to: path)
    } catch {
      print("[launch] could not write \(path):", error)
    }
  }
}
