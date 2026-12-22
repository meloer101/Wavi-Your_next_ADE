// The phone link's files and photos (PRD F22): the identity and the paired devices in a private folder, photos written
// for the agent, a session's transcript served and pushed (devices.ts, index.ts, photos.ts, feed.ts). Real files in a
// temporary folder, never the user's profile.
import Foundation
import Synchronization
import Testing

@testable import WaviCore
@testable import WaviKit

private func temporaryFolder() throws -> String {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("wavi-remote-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url.path
}

private func mode(_ path: String) throws -> Int {
  (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

@Test func identityIsMadeOnceAndKeptPrivate() throws {
  let root = try temporaryFolder()
  defer { try? FileManager.default.removeItem(atPath: root) }
  let dir = RemoteFiles.dataDir(userData: root)
  let first = try RemoteFiles.loadIdentity(dir: dir)
  #expect(try RemoteFiles.loadIdentity(dir: dir).publicKey == first.publicKey)
  #expect(try mode(dir) == 0o700)
  #expect(try mode("\(dir)/identity.pem") == 0o600)
  #expect(try String(contentsOfFile: "\(dir)/identity.pem", encoding: .utf8).hasPrefix("-----BEGIN PRIVATE KEY-----\n"))
  // A foreign file is replaced.
  try "junk".write(toFile: "\(dir)/identity.pem", atomically: true, encoding: .utf8)
  #expect(try RemoteFiles.loadIdentity(dir: dir).publicKey != first.publicKey)
  #expect(try mode("\(dir)/identity.pem") == 0o600)
}

@Test func devicesAreStoredPrivatelyAndEvictedPastTheLimit() throws {
  let root = try temporaryFolder()
  defer { try? FileManager.default.removeItem(atPath: root) }
  let dir = RemoteFiles.dataDir(userData: root)
  let clock = Mutex(1_000.0)
  let store = DeviceStore(io: .file(dir: dir), now: { clock.withLock { $0 } })
  #expect(store.list().isEmpty)
  let (phone, evicted) = try store.add(name: "  Jacoy 的 iPhone  ")
  #expect(evicted.isEmpty)
  #expect(phone.name == "Jacoy 的 iPhone")
  #expect(phone.lastSeenAt == 1_000)
  #expect(RemoteCrypto.fromB64u(phone.secret, count: 32) != nil)
  #expect(RemoteCrypto.fromB64u(phone.id, count: 12) != nil)
  #expect(try mode("\(dir)/devices.json") == 0o600)
  #expect(try store.add(name: " ").device.name == "iPhone")
  // Read back from the file.
  #expect(DeviceStore(io: .file(dir: dir)).list() == store.list())
  clock.withLock { $0 = 2_000 }
  try store.touch(phone.id)
  #expect(DeviceStore(io: .file(dir: dir)).get(phone.id)?.lastSeenAt == 2_000)
  #expect(try store.remove(phone.id))
  #expect(try !store.remove(phone.id))
  #expect(DeviceStore(io: .file(dir: dir)).get(phone.id) == nil)
  // The oldest go past StoredDevice.maxDevices.
  var added: [String] = store.list().map(\.id)
  for i in 0..<StoredDevice.maxDevices {
    let (device, evicted) = try store.add(name: "p\(i)")
    added.append(device.id)
    #expect(
      evicted == (added.count > StoredDevice.maxDevices ? [added[added.count - StoredDevice.maxDevices - 1]] : []))
  }
  #expect(store.list().map(\.id) == Array(added.suffix(StoredDevice.maxDevices)))
  // A missing or broken file reads as no devices.
  try "{".write(toFile: "\(dir)/devices.json", atomically: true, encoding: .utf8)
  #expect(DeviceStore(io: .file(dir: dir)).list().isEmpty)
}

@Test func aStaleTouchIsNeverSavedAfterARevoke() throws {
  // The touch's save is held until the revoke has had its chance: the revoke has to wait for it, so the last list
  // on disk is the revoke's.
  let saved = Mutex<[[String]]>([])
  let hold = Mutex(false)
  let entered = DispatchSemaphore(value: 0)
  let release = DispatchSemaphore(value: 0)
  let store = DeviceStore(
    io: DeviceIo(
      load: { nil },
      save: { list in
        if hold.withLock({ held in
          defer { held = false }
          return held
        }) {
          entered.signal()
          release.wait()
        }
        saved.withLock { $0.append(list.map(\.id)) }
      }))
  let phone = try store.add(name: "a").device
  hold.withLock { $0 = true }
  let touched = DispatchSemaphore(value: 0)
  Thread {
    try? store.touch(phone.id)
    touched.signal()
  }.start()
  entered.wait()
  let revoked = DispatchSemaphore(value: 0)
  Thread {
    _ = try? store.remove(phone.id)
    revoked.signal()
  }.start()
  let waitedForTheTouch = revoked.wait(timeout: .now() + 0.3) == .timedOut
  #expect(waitedForTheTouch)
  release.signal()
  touched.wait()
  if waitedForTheTouch { revoked.wait() }
  #expect(saved.withLock { $0.last } == [])
  #expect(store.list().isEmpty)
}

@Test func aWriteNeverUsesAnotherWritersTempFile() throws {
  let root = try temporaryFolder()
  defer { try? FileManager.default.removeItem(atPath: root) }
  let file = "\(root)/devices.json"
  // What a write with the old fixed name would truncate and rename away.
  let other = "\(file).\(getpid()).tmp"
  try "other".write(toFile: other, atomically: false, encoding: .utf8)
  try AtomicFile.writePrivate("[]", to: file)
  #expect(try String(contentsOfFile: file, encoding: .utf8) == "[]")
  #expect(try String(contentsOfFile: other, encoding: .utf8) == "other")
  #expect(
    try FileManager.default.contentsOfDirectory(atPath: root).sorted() == [
      "devices.json", "devices.json.\(getpid()).tmp",
    ])
}

@Test func aChangeThatCannotBeSavedIsUndone() throws {
  let fail = Mutex(false)
  let clock = Mutex(1_000.0)
  let store = DeviceStore(
    io: DeviceIo(load: { nil }, save: { _ in if fail.withLock({ $0 }) { throw POSIXError(.ENOSPC) } }),
    now: {
      clock.withLock {
        $0 += 1
        return $0
      }
    })
  for i in 0..<StoredDevice.maxDevices { _ = try store.add(name: "p\(i)") }
  let before = store.list()
  fail.withLock { $0 = true }
  // A pairing that is not saved evicts nobody.
  #expect(throws: POSIXError(.ENOSPC)) { _ = try store.add(name: "new") }
  #expect(store.list() == before)
  #expect(throws: POSIXError(.ENOSPC)) { try store.remove(before[0].id) }
  #expect(store.list() == before)
  #expect(throws: POSIXError(.ENOSPC)) { try store.touch(before[0].id) }
  #expect(store.list() == before)
}

// MARK: - Photos

private let jpeg = Data([0xff, 0xd8, 0xff, 0xe0, 0, 0x10])
private let png = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0])
private let heic = Data([0, 0, 0, 0x18]) + Data("ftypheic".utf8) + Data(count: 8)

@Test func photosAreWrittenAndHeicTurnedIntoJpeg() async throws {
  let dir = try temporaryFolder()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let converted = Mutex<[String]>([])
  let paths = try await RemotePhotos.save(
    dir: "\(dir)/attachments",
    photos: [jpeg, heic, png].map { RemotePhoto(data: $0.base64EncodedString(), name: "IMG.HEIC") },
    toJpeg: { from, to in
      converted.withLock { $0.append(from) }
      try jpeg.write(to: URL(fileURLWithPath: to))
    }, now: { 1_730_000_000_000 })
  #expect(paths.map { String($0.suffix(4)) } == [".jpg", ".jpg", ".png"])
  #expect(paths.allSatisfy { ($0 as NSString).lastPathComponent.hasPrefix("phone-1730000000000-") })
  #expect(try Data(contentsOf: URL(fileURLWithPath: paths[1])) == jpeg)
  #expect(try Data(contentsOf: URL(fileURLWithPath: paths[2])) == png)
  let heicPath = try #require(converted.withLock { $0 }.first)
  // The HEIC itself is not left behind.
  #expect(!FileManager.default.fileExists(atPath: heicPath))
  #expect(try await RemotePhotos.save(dir: dir, photos: []).isEmpty)
}

@Test func badPhotosAreRefusedWithTheirReason() async throws {
  let dir = try temporaryFolder()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  await #expect(throws: PhotoProblem.unsupported) {
    try await RemotePhotos.save(dir: dir, photos: [RemotePhoto(data: Data("%PDF-1.7".utf8).base64EncodedString())])
  }
  await #expect(throws: PhotoProblem.tooLarge) {
    try await RemotePhotos.save(dir: dir, photos: [RemotePhoto(data: "")])
  }
  await #expect(throws: PhotoProblem.heic) {
    try await RemotePhotos.save(
      dir: dir, photos: [RemotePhoto(data: heic.base64EncodedString())], toJpeg: { _, _ in throw CancellationError() })
  }
  // Nothing of the failed HEIC is left.
  #expect(try FileManager.default.contentsOfDirectory(atPath: dir).isEmpty)
}

/// The real `sips` turns a real HEIC into a JPEG (macOS's own tool, run here once).
@Test func sipsConvertsAHeic() async throws {
  let dir = try temporaryFolder()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  // A 1×1 PNG turned into HEIC by sips itself, then back through the photo path.
  let pngFile = "\(dir)/dot.png"
  try Data(
    base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
    .write(to: URL(fileURLWithPath: pngFile))
  let made = await ProcessRunner.run(
    "/usr/bin/sips", ["-s", "format", "heic", pngFile, "--out", "\(dir)/dot.heic"],
    RunOptions(cwd: dir, env: ["PATH": "/usr/bin:/bin"], timeoutMs: 30_000, lang: .en))
  try #require(made.code == 0, "sips could not make a HEIC: \(made.stderr)")
  let data = try Data(contentsOf: URL(fileURLWithPath: "\(dir)/dot.heic"))
  #expect(Remote.sniffPhoto(data) == .heic)
  let paths = try await RemotePhotos.save(dir: "\(dir)/out", photos: [RemotePhoto(data: data.base64EncodedString())])
  #expect(Remote.sniffPhoto(try Data(contentsOf: URL(fileURLWithPath: paths[0]))) == .jpg)
}

/// A file picked in 文件 keeps its own name after Wavi's prefix; a photo's name is not used.
@Test func namedFilesKeepTheirName() async throws {
  let dir = try temporaryFolder()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let pdf = Data("%PDF-1.7".utf8)
  let paths = try await RemotePhotos.save(
    dir: dir, photos: [RemotePhoto(data: pdf.base64EncodedString(), name: "需求 v2.pdf")], now: { 1_730_000_000_000 })
  let name = (paths[0] as NSString).lastPathComponent
  #expect(name.hasPrefix("phone-1730000000000-") && name.hasSuffix("-需求 v2.pdf"))
  #expect(try Data(contentsOf: URL(fileURLWithPath: paths[0])) == pdf)
}

// MARK: - Feed

private func line(_ fields: [(String, OrderedJSON)]) -> String {
  OrderedJSON.object(
    JSONObject([("timestamp", .string("2026-11-01T10:00:00.000Z")), ("cwd", .string("/w"))] + fields)
  ).stringify() + "\n"
}

private func user(_ text: String) -> String {
  line([("type", .string("user")), ("message", .object(JSONObject([("content", .string(text))])))])
}

private func reply(_ text: String) -> String {
  let block = OrderedJSON.object(JSONObject([("type", .string("text")), ("text", .string(text))]))
  return line([
    ("type", .string("assistant")),
    ("message", .object(JSONObject([("id", .string(text)), ("content", .array([block]))]))),
  ])
}

private final class FakeWatch: FeedWatch, @unchecked Sendable {
  let closed = Mutex(false)
  func close() { closed.withLock { $0 = true } }
}

/// A hub with a watch the test fires by hand, and what it pushed.
private final class Harness: @unchecked Sendable {
  let pushed = Mutex<[(to: String, event: OrderedJSON)]>([])
  let triggers = Mutex<[String: @Sendable () -> Void]>([:])
  let watches = Mutex<[FakeWatch]>([])
  let sources: Mutex<[String: FeedSource]>
  let watched = Mutex<[Set<String>]>([])
  var hub: FeedHub!

  init(_ sources: [String: FeedSource]) {
    self.sources = Mutex(sources)
    hub = FeedHub(
      sourceOf: { [unowned self] id in self.sources.withLock { $0[id] } },
      push: { [unowned self] to, event in self.pushed.withLock { $0.append((to, event)) } }, lang: .zh,
      watchFile: { [unowned self] path, onChange in
        let watch = FakeWatch()
        self.triggers.withLock { $0[path] = onChange }
        self.watches.withLock { $0.append(watch) }
        return watch
      }, onWatched: { [unowned self] ids in self.watched.withLock { $0.append(ids) } })
  }

  var open: Int { watches.withLock { $0.filter { !$0.closed.withLock { $0 } }.count } }
  var events: [OrderedJSON] { pushed.withLock { $0.map(\.event) } }

  func waitForPushes(_ count: Int) async throws {
    for _ in 0..<200 where pushed.withLock({ $0.count }) < count { try await Task.sleep(for: .milliseconds(10)) }
    try #require(pushed.withLock { $0.count } >= count)
  }
}

private func text(_ item: ChatItem) -> String? {
  switch item {
  case .user(let i): i.text
  case .text(let i): i.text
  default: nil
  }
}

@Test func feedServesPagesNewestFirst() async throws {
  let dir = try temporaryFolder()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let path = "\(dir)/s.jsonl"
  try (0..<250).map { user("q\($0)") }.joined().write(toFile: path, atomically: true, encoding: .utf8)
  let h = Harness(["s1": FeedSource(agent: .claude, path: path)])
  let newest = try #require(await h.hub.page("s1"))
  #expect(newest.start == 50 && newest.total == 250 && newest.items.count == 200)
  let older = try #require(await h.hub.page("s1", before: 50))
  #expect(older.start == 0 && older.total == 250 && text(older.items[0]) == "q0")
  #expect(await h.hub.page("nope") == nil)
  // Nobody watches: nothing stays open.
  #expect(h.open == 0)
}

@Test func feedPushesWhatIsAppendedToWatchers() async throws {
  let dir = try temporaryFolder()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let path = "\(dir)/s.jsonl"
  try user("hi").write(toFile: path, atomically: true, encoding: .utf8)
  let h = Harness(["s1": FeedSource(agent: .claude, path: path)])
  _ = await h.hub.page("s1")
  await h.hub.watch("c1", "s1")
  _ = await h.hub.page("s1")
  #expect(h.open == 1)
  let handle = try #require(FileHandle(forWritingAtPath: path))
  try handle.seekToEnd()
  try handle.write(contentsOf: Data(reply("hello").utf8))
  try handle.close()
  h.triggers.withLock { $0[path] }?()
  try await h.waitForPushes(1)
  let event = try #require(h.events.first)
  #expect(h.pushed.withLock { $0[0].to } == "c1")
  #expect(event.object?["event"]?.string == "feed")
  let data = event.object?["data"]?.object
  #expect(data?["session"]?.string == "s1" && data?["start"]?.number == 1 && data?["reset"] == nil)
  #expect(data?["items"]?.array?.first?.object?["text"]?.string == "hello")
  await h.hub.drop("c1")
  #expect(h.open == 0)
}

@Test func feedReadsHalfWrittenLinesAndCutCharactersWhole() async throws {
  let dir = try temporaryFolder()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let path = "\(dir)/s.jsonl"
  let whole = Data((user("a") + user("续期失败")).utf8)
  // Cut inside the 3-byte UTF-8 of 失.
  let cut = whole.count - Data("失败\"}}\n".utf8).count + 1
  try whole.prefix(cut).write(to: URL(fileURLWithPath: path))
  let h = Harness(["s1": FeedSource(agent: .claude, path: path)])
  await h.hub.watch("c1", "s1")
  #expect(try #require(await h.hub.page("s1")).items.count == 1)
  let handle = try #require(FileHandle(forWritingAtPath: path))
  try handle.seekToEnd()
  try handle.write(contentsOf: whole.suffix(from: cut))
  try handle.close()
  let page = try #require(await h.hub.page("s1"))
  #expect(page.items.map(text) == ["a", "续期失败"])
  await h.hub.drop("c1")
}

@Test func feedPushesAPageReadAndEverythingAnewWhenTheFileShrank() async throws {
  let dir = try temporaryFolder()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let path = "\(dir)/s.jsonl"
  try user("one").write(toFile: path, atomically: true, encoding: .utf8)
  let h = Harness(["s1": FeedSource(agent: .claude, path: path)])
  await h.hub.watch("c1", "s1")
  _ = await h.hub.page("s1")
  try (user("one") + user("two")).write(toFile: path, atomically: false, encoding: .utf8)
  _ = await h.hub.page("s1", before: 1)
  #expect(h.events.count == 1)
  #expect(h.events.first?.object?["data"]?.object?["start"]?.number == 1)
  try user("fresh").write(toFile: path, atomically: false, encoding: .utf8)
  _ = await h.hub.page("s1")
  let reset = try #require(h.events.last?.object?["data"]?.object)
  #expect(reset["reset"] == .bool(true) && reset["start"]?.number == 0)
  #expect(reset["items"]?.array?.first?.object?["text"]?.string == "fresh")
  await h.hub.drop("c1")
}

@Test func feedStartsOverOnAnotherTranscriptAndServesPhonesThatWaited() async throws {
  let dir = try temporaryFolder()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  try user("old").write(toFile: "\(dir)/a.jsonl", atomically: true, encoding: .utf8)
  try user("new").write(toFile: "\(dir)/b.jsonl", atomically: true, encoding: .utf8)
  let h = Harness(["s1": FeedSource(agent: .claude, path: "\(dir)/a.jsonl")])
  await h.hub.watch("c1", "s1")
  #expect(try #require(await h.hub.page("s1")).items.map(text) == ["old"])
  h.sources.withLock { $0["s1"] = FeedSource(agent: .claude, path: "\(dir)/b.jsonl") }
  #expect(try #require(await h.hub.page("s1")).items.map(text) == ["new"])
  #expect(
    h.events.contains {
      $0.stringify() == #"{"event":"feed","data":{"session":"s1","items":[],"start":0,"reset":true}}"#
    })
  await h.hub.drop("c1")
  // A phone that opened a session before its agent started is served once the transcript is known.
  h.pushed.withLock { $0 = [] }
  await h.hub.watch("c2", "s2")
  #expect(await h.hub.page("s2") == nil)
  h.sources.withLock { $0["s2"] = FeedSource(agent: .claude, path: "\(dir)/b.jsonl") }
  await h.hub.retry()
  try await h.waitForPushes(2)
  #expect(h.events[0].object?["data"]?.object?["reset"] == .bool(true))
  let served = try #require(h.events[1].object?["data"]?.object)
  #expect(served["reset"] == .bool(true) && served["items"]?.array?.count == 1)
  await h.hub.stop()
}

private func said(_ id: String, _ text: String) -> ChatItem { .text(ChatText(id: id, at: 1, text: text)) }

/// What the last push carried.
private func data(_ event: OrderedJSON?) -> JSONObject? { event?.object?["data"]?.object }

@Test func aGuiSessionWithNoTranscriptIsServedFromTheWindow() async throws {
  let h = Harness([:])
  await h.hub.watch("c1", "s1")
  #expect(h.watched.withLock { $0 } == [["s1"]])
  #expect(await h.hub.page("s1") == nil)
  // Starting: the phone is told so, with nothing in the conversation yet.
  await h.hub.gui("s1", RemoteGuiFeed(starting: true))
  #expect(data(h.events.last)?["starting"] == .bool(true) && data(h.events.last)?["reset"] == .bool(true))
  // A phone opening it while the window has not answered yet gets that answer as its first page.
  await h.hub.watch("c2", "s2")
  async let first = h.hub.firstPage("s2")
  try await Task.sleep(for: .milliseconds(60))
  await h.hub.gui("s2", RemoteGuiFeed(items: [said("x", "there")]))
  #expect(await first?.items.map(text) == ["there"])
  await h.hub.drop("c2")
  // The reply as it is written, then as an item: only what changed is sent, and what is absent is over.
  let asked = ChatItem.user(ChatUser(id: "u", at: 1, text: "hi", images: 0))
  await h.hub.gui("s1", RemoteGuiFeed(items: [asked], live: GuiLive(kind: .text, text: "he")))
  #expect(data(h.events.last)?["start"]?.number == 0 && data(h.events.last)?["starting"] == nil)
  #expect(data(h.events.last)?["live"]?.object?["text"]?.string == "he")
  await h.hub.gui("s1", RemoteGuiFeed(items: [asked, said("t", "hello")], queued: [GuiQueued(id: "q", text: "next")]))
  let last = try #require(data(h.events.last))
  #expect(last["start"]?.number == 1 && last["items"]?.array?.count == 1 && last["reset"] == nil)
  #expect(last["live"] == nil && last["queued"]?.array?.first?.object?["text"]?.string == "next")
  // The same again is no news; a page has it all.
  let count = h.events.count
  await h.hub.gui("s1", RemoteGuiFeed(items: [asked, said("t", "hello")], queued: [GuiQueued(id: "q", text: "next")]))
  #expect(h.events.count == count)
  let page = try #require(await h.hub.page("s1"))
  #expect(page.items.map(text) == ["hi", "hello"] && page.now.map(\.0) == ["queued"])
  // Why the agent ended goes with an unchanged conversation.
  await h.hub.gui("s1", RemoteGuiFeed(items: [asked, said("t", "hello")], failure: "dsh exited"))
  #expect(data(h.events.last)?["failure"]?.string == "dsh exited" && data(h.events.last)?["start"]?.number == 2)
  // Starting again reads the conversation back: what was there stays until then.
  await h.hub.gui("s1", RemoteGuiFeed(starting: true))
  #expect(try #require(await h.hub.page("s1")).items.count == 2)
  // Nobody looks: nothing is kept.
  await h.hub.drop("c1")
  #expect(h.watched.withLock { $0.last } == [])
  #expect(await h.hub.page("s1") == nil)
}

@Test func aGuiSessionTakesOverFromItsTranscriptOnceItHasItems() async throws {
  let dir = try temporaryFolder()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let path = "\(dir)/s.jsonl"
  try user("from the file").write(toFile: path, atomically: true, encoding: .utf8)
  let h = Harness(["s1": FeedSource(agent: .claude, path: path)])
  await h.hub.watch("c1", "s1")
  _ = await h.hub.page("s1")
  await h.hub.gui("s1", RemoteGuiFeed(starting: true))
  let kept = try #require(data(h.events.last))
  #expect(kept["start"]?.number == 1 && kept["reset"] == nil && kept["starting"] == .bool(true))
  // More than a page: the newest page goes, the rest on request.
  let many = (0..<250).map { said("t\($0)", "m\($0)") }
  await h.hub.gui("s1", RemoteGuiFeed(items: many))
  let taken = try #require(data(h.events.last))
  #expect(taken["reset"] == .bool(true) && taken["start"]?.number == 50 && taken["items"]?.array?.count == 200)
  #expect(h.open == 0)
  let older = try #require(await h.hub.page("s1", before: 50))
  #expect(older.start == 0 && older.items.map(text).first == "m0")
  // Rewound to before what a phone may have: the newest page anew, never an empty one.
  await h.hub.gui("s1", RemoteGuiFeed(items: Array(many.prefix(20))))
  let rewound = try #require(data(h.events.last))
  #expect(rewound["reset"] == .bool(true) && rewound["start"]?.number == 0 && rewound["items"]?.array?.count == 20)
  // Its hooks and its file have no more say.
  let count = h.events.count
  await h.hub.nudge("s1")
  try await Task.sleep(for: .milliseconds(200))
  #expect(h.events.count == count && h.open == 0)
}
