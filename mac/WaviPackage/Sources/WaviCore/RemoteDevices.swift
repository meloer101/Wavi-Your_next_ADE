// The phone link's files (PRD F22, 设置 · 手机 · 已配对的设备): the Mac's identity (`identity.pem`) and the paired phones
// (`devices.json`), each phone with its own 32-byte secret, under `<userData>/remote`, the folder 0700 and the files
// 0600. Revoking a phone deletes its secret, so it cannot connect again until it pairs anew. The port of
// src/main/remote/devices.ts and of index.ts's `writePrivate` / `loadIdentity` / `deviceStore`.
import Darwin
import Foundation
import Synchronization
import WaviKit

public enum RemoteFiles {
  /// `<userData>/remote`.
  public static func dataDir(userData: String) -> String { (userData as NSString).appendingPathComponent("remote") }

  /// The Mac's X25519 key, made once per profile (an unreadable or foreign file is replaced).
  public static func loadIdentity(dir: String) throws -> RemoteCrypto.Identity {
    let file = (dir as NSString).appendingPathComponent("identity.pem")
    if let text = try? String(contentsOfFile: file, encoding: .utf8), let kept = RemoteCrypto.identityFromPem(text) {
      return kept
    }
    let identity = RemoteCrypto.newIdentity()
    try AtomicFile.writePrivate(RemoteCrypto.identityToPem(identity), to: file)
    return identity
  }
}

/// Where the paired devices are kept: `load` gives the file's JSON (nil when missing or unreadable), `save` writes them.
public struct DeviceIo: Sendable {
  public var load: @Sendable () -> OrderedJSON?
  public var save: @Sendable ([StoredDevice]) throws -> Void

  public init(load: @escaping @Sendable () -> OrderedJSON?, save: @escaping @Sendable ([StoredDevice]) throws -> Void) {
    self.load = load
    self.save = save
  }

  /// `<dir>/devices.json`, written private.
  public static func file(dir: String) -> DeviceIo {
    let file = (dir as NSString).appendingPathComponent("devices.json")
    return DeviceIo(
      load: { (try? String(contentsOfFile: file, encoding: .utf8)).flatMap(OrderedJSON.parse) },
      save: { devices in try AtomicFile.writePrivate(OrderedJSON.array(devices.map(\.json)).stringify(), to: file) })
  }
}

/// The paired phones. A failed save is thrown to the caller after the list changed in memory, as the TS's
/// `writeFileSync` throws out of `add` / `remove` / `touch`.
public final class DeviceStore: Sendable {
  private let io: DeviceIo
  private let now: @Sendable () -> Double
  private let devices: Mutex<[StoredDevice]>

  public init(io: DeviceIo, now: @escaping @Sendable () -> Double = WallClock.milliseconds) {
    self.io = io
    self.now = now
    devices = Mutex(StoredDevice.parseList(io.load()))
  }

  public func list() -> [StoredDevice] { devices.withLock { $0 } }

  public func get(_ id: String?) -> StoredDevice? {
    guard let id else { return nil }
    return devices.withLock { list in list.first { $0.id == id } }
  }

  /// A newly paired phone; the oldest ones go when there are already `StoredDevice.maxDevices` (`evicted`, to
  /// disconnect).
  public func add(name: String) throws -> (device: StoredDevice, evicted: [String]) {
    let device = StoredDevice(
      id: RemoteCrypto.b64u(RemoteCrypto.random(12)), name: StoredDevice.deviceName(name),
      secret: RemoteCrypto.b64u(RemoteCrypto.random(32)), lastSeenAt: now())
    let (kept, evicted) = devices.withLock { list -> ([StoredDevice], [String]) in
      let all = list + [device]
      let evicted = all.prefix(max(0, all.count - StoredDevice.maxDevices)).map(\.id)
      list = Array(all.suffix(StoredDevice.maxDevices))
      return (list, evicted)
    }
    try io.save(kept)
    return (device, evicted)
  }

  @discardableResult
  public func remove(_ id: String) throws -> Bool {
    let kept = devices.withLock { list -> [StoredDevice]? in
      let next = list.filter { $0.id != id }
      guard next.count != list.count else { return nil }
      list = next
      return next
    }
    guard let kept else { return false }
    try io.save(kept)
    return true
  }

  public func touch(_ id: String) throws {
    let at = now()
    let kept = devices.withLock { list -> [StoredDevice]? in
      guard let i = list.firstIndex(where: { $0.id == id }) else { return nil }
      list[i].lastSeenAt = at
      return list
    }
    if let kept { try io.save(kept) }
  }
}
