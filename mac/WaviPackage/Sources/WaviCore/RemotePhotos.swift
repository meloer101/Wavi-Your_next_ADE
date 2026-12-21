// Photos from the phone (PRD F22, Figma 45G) become files the agent can read: their type is sniffed from the bytes
// (iOS sends HEIC, or no type at all), HEIC is turned into JPEG with macOS's own `sips` — Claude only turns png / jpg /
// gif / webp paths into images (PRD §6.16) — and they land in F19's attachments folder. A file picked in 文件
// (Figma B5, C4) that is no photo keeps its own name after Wavi's prefix. The port of src/main/remote/photos.ts.
import Foundation
import WaviKit

public enum RemotePhotos {
  /// Turns the file at `from` into a JPEG at `to`; throws when it cannot.
  public typealias ToJpeg = @Sendable (_ from: String, _ to: String) async throws -> Void

  struct ConversionFailed: Error {}

  /// `/usr/bin/sips -s format jpeg <from> --out <to>`, 30 s at most.
  public static let sips: ToJpeg = { from, to in
    let ran = await ProcessRunner.run(
      "/usr/bin/sips", ["-s", "format", "jpeg", from, "--out", to],
      RunOptions(cwd: "/", env: ["PATH": "/usr/bin:/bin"], timeoutMs: 30_000, lang: .en))
    if ran.code != 0 { throw ConversionFailed() }
  }

  /// Writes the photos and files (base64, as the phone sent them) into `dir`; returns their paths in order. Throws a
  /// `PhotoProblem` (its message is the user's) on a bad photo, or bytes that are no photo and have no name.
  public static func save(
    dir: String, photos: [RemotePhoto], toJpeg: ToJpeg = sips, now: @Sendable () -> Double = WallClock.milliseconds
  ) async throws -> [String] {
    if photos.isEmpty { return [] }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    var paths: [String] = []
    for photo in photos {
      let bytes = Remote.decodeBase64(photo.data)
      if bytes.isEmpty || bytes.count > Remote.Limits.photoBytes { throw PhotoProblem.tooLarge }
      let random = RemoteCrypto.random(3).map { String(format: "%02x", $0) }.joined()
      let stem = (dir as NSString).appendingPathComponent("phone-\(Int64(now()))-\(random)")
      guard let type = Remote.sniffPhoto(bytes) else {
        guard let name = photo.name else { throw PhotoProblem.unsupported }
        try bytes.write(to: URL(fileURLWithPath: "\(stem)-\(name)"))
        paths.append("\(stem)-\(name)")
        continue
      }
      if type != .heic {
        try bytes.write(to: URL(fileURLWithPath: "\(stem).\(type.rawValue)"))
        paths.append("\(stem).\(type.rawValue)")
        continue
      }
      try bytes.write(to: URL(fileURLWithPath: "\(stem).heic"))
      do {
        try await toJpeg("\(stem).heic", "\(stem).jpg")
      } catch {
        try? FileManager.default.removeItem(atPath: "\(stem).heic")
        throw PhotoProblem.heic
      }
      try? FileManager.default.removeItem(atPath: "\(stem).heic")
      paths.append("\(stem).jpg")
    }
    return paths
  }
}
