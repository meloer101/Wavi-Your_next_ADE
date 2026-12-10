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

  /// Writes `content` through a temp file of its own (`<file>.<pid>.<random>.tmp`, so two writes never share one)
  /// with mode 0600 (the folder made 0700 first), then renames it in place; a failed write leaves no temp file.
  public static func writePrivate(_ file: String, _ content: String) throws {
    let dir = (file as NSString).deletingLastPathComponent
    try FileManager.default.createDirectory(
      atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let tmp = "\(file).\(getpid()).\(RemoteCrypto.b64u(RemoteCrypto.random(9))).tmp"
    let fd = Darwin.open(tmp, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    do {
      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      // The mode before the rename, so once the file is in place nothing more can fail (disk and memory never part).
      guard fchmod(fd, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      try handle.write(contentsOf: Data(content.utf8))
      try handle.close()
      guard Darwin.rename(tmp, file) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    } catch {
      unlink(tmp)
      throw error
    }
  }

  /// The Mac's X25519 key, made once per profile (an unreadable or foreign file is replaced).
  public static func loadIdentity(dir: String) throws -> RemoteCrypto.Identity {
    let file = (dir as NSString).appendingPathComponent("identity.pem")
    if let text = try? String(contentsOfFile: file, encoding: .utf8), let kept = RemoteCrypto.identityFromPem(text) {
      return kept
    }
    let identity = RemoteCrypto.newIdentity()
    try writePrivate(file, RemoteCrypto.identityToPem(identity))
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
      save: { devices in try RemoteFiles.writePrivate(file, OrderedJSON.array(devices.map(\.json)).stringify()) })
  }
}

/// The paired phones. Each change is saved while the list is held, so saves land in the order of the changes (a
/// touch's older list never overwrites a revoke). A failed save is thrown to the caller, as the TS's `writeFileSync`
/// throws out of `add` / `remove` / `touch`, and the change is undone in memory: the list stays what is on disk (a
/// revoke that could not be saved has not happened, a pairing that could not be saved evicts nobody).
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

  /// `next`, saved and then kept; the list is unchanged when the save throws.
  private static func commit(_ list: inout [StoredDevice], _ next: [StoredDevice], _ io: DeviceIo) throws {
    try io.save(next)
    list = next
  }

  /// A newly paired phone; the oldest ones go when there are already `StoredDevice.maxDevices` (`evicted`, to
  /// disconnect).
  public func add(name: String) throws -> (device: StoredDevice, evicted: [String]) {
    let device = StoredDevice(
      id: RemoteCrypto.b64u(RemoteCrypto.random(12)), name: StoredDevice.deviceName(name),
      secret: RemoteCrypto.b64u(RemoteCrypto.random(32)), lastSeenAt: now())
    let evicted = try devices.withLock { list throws -> [String] in
      let all = list + [device]
      let evicted = all.prefix(max(0, all.count - StoredDevice.maxDevices)).map(\.id)
      try Self.commit(&list, Array(all.suffix(StoredDevice.maxDevices)), io)
      return evicted
    }
    return (device, evicted)
  }

  @discardableResult
  public func remove(_ id: String) throws -> Bool {
    try devices.withLock { list throws -> Bool in
      let next = list.filter { $0.id != id }
      guard next.count != list.count else { return false }
      try Self.commit(&list, next, io)
      return true
    }
  }

  public func touch(_ id: String) throws {
    let at = now()
    try devices.withLock { list throws in
      guard let i = list.firstIndex(where: { $0.id == id }) else { return }
      var next = list
      next[i].lastSeenAt = at
      try Self.commit(&list, next, io)
    }
  }
}
