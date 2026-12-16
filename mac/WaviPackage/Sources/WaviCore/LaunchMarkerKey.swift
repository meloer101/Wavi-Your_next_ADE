// The key the launch script's OSC 7771 marker tokens are derived from (AgentLaunch.markerToken): 32 random bytes in
// `<profile>/launch-marker-key`, readable by this user only, made on first use and kept, so a session launched by an
// earlier run of the app is recognised after a relaunch. Never handed to a session: only its derived token is.
import Foundation
import WaviKit

public enum LaunchMarkerKey {
  public static let fileName = "launch-marker-key"

  /// The profile's key, made now if there is none; nil when it can be neither read nor written.
  public static func load(profileDir: String) -> [UInt8]? {
    let path = (profileDir as NSString).appendingPathComponent(fileName)
    if let text = try? AtomicFile.read(path), let key = decode(text) { return key }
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
