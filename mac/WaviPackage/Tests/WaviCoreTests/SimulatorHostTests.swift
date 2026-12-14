// SimulatorHost / SimDeviceSession lifecycle with a fake helper, stream, socket and clock (the port of
// src/main/simulator/session.test.ts): who starts and stops the helper, when frames are read, and how failures and
// retries play out; and SimulatorService (index.ts without IPC) over the same fakes.
import Foundation
import Testing
import WaviKit

@testable import WaviCore

private let udid = "D08CB4F0-C5A9-47B3-B65E-B395108FF267"
private let idleMs = 60_000
private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])

/// setTimeout under vi.useFakeTimers: sleepers wake only when the test advances the clock.
final class ManualClock: @unchecked Sendable {
  private let lock = NSLock()
  private var now = 0
  private var sleepers: [(id: UUID, deadline: Int, continuation: CheckedContinuation<Void, any Error>)] = []
  private var cancelled: Set<UUID> = []

  var pending: Int { lock.withLock { sleepers.count } }

  func sleep(_ ms: Int) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        lock.lock()
        if cancelled.remove(id) != nil {
          lock.unlock()
          continuation.resume(throwing: CancellationError())
          return
        }
        sleepers.append((id, now + ms, continuation))
        lock.unlock()
      }
    } onCancel: {
      lock.lock()
      if let index = sleepers.firstIndex(where: { $0.id == id }) {
        let sleeper = sleepers.remove(at: index)
        lock.unlock()
        sleeper.continuation.resume(throwing: CancellationError())
      } else {
        cancelled.insert(id)
        lock.unlock()
      }
    }
  }

  func advance(_ ms: Int) {
    lock.lock()
    now += ms
    let due = sleepers.filter { $0.deadline <= now }.sorted { $0.deadline < $1.deadline }
    sleepers.removeAll { $0.deadline <= now }
    lock.unlock()
    for sleeper in due { sleeper.continuation.resume() }
  }
}

/// Polls `condition` until it holds (3 s at most).
func eventually(
  _ what: String = "", _ condition: @escaping () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation
) async {
  for _ in 0..<1500 {
    if await condition() { return }
    try? await Task.sleep(for: .milliseconds(2))
  }
  Issue.record("never happened: \(what)", sourceLocation: sourceLocation)
}

/// Lets started work run (for checks that something did not happen).
func settle() async { try? await Task.sleep(for: .milliseconds(30)) }

final class FakeHelper: SimHelperHandle, @unchecked Sendable {
  private unowned let fakes: Fakes
  private let lock = NSLock()
  private var exited = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private var stops = 0
  /// Set: `stop` waits for `release()` (a helper that takes its time to die).
  private var held: [CheckedContinuation<Void, Never>]? = nil

  init(fakes: Fakes, holdStop: Bool = false) {
    self.fakes = fakes
    if holdStop { held = [] }
  }

  func openStream() -> any SimFrameSource { fakes.makeStream() }

  func openSocket() -> any SimInputChannel { fakes.makeSocket() }

  /// Lets every waiting `stop` finish, and later ones at once.
  func release() {
    let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
      defer { held = nil }
      return held ?? []
    }
    for continuation in waiting { continuation.resume() }
  }

  var stopCount: Int { lock.withLock { stops } }

  func exit() {
    lock.lock()
    exited = true
    let all = waiters
    waiters = []
    lock.unlock()
    for waiter in all { waiter.resume() }
  }

  func waitExit() async {
    await withCheckedContinuation { continuation in
      lock.lock()
      if exited {
        lock.unlock()
        continuation.resume()
      } else {
        waiters.append(continuation)
        lock.unlock()
      }
    }
  }

  func stop() async {
    lock.withLock { stops += 1 }
    await withCheckedContinuation { continuation in
      lock.lock()
      if held != nil {
        held!.append(continuation)
        lock.unlock()
      } else {
        lock.unlock()
        continuation.resume()
      }
    }
    exit()
  }
}

final class FakeStream: SimFrameSource, @unchecked Sendable {
  let events: AsyncStream<SimStreamEvent>
  private let continuation: AsyncStream<SimStreamEvent>.Continuation
  private let lock = NSLock()
  private var isStopped = false

  init() { (events, continuation) = AsyncStream.makeStream() }

  var stopped: Bool { lock.withLock { isStopped } }
  func frame(_ data: Data) { continuation.yield(.frame(data)) }

  func end(_ reason: String?) {
    continuation.yield(.end(reason))
    continuation.finish()
  }

  func stop() {
    lock.withLock { isStopped = true }
    continuation.finish()
  }
}

final class FakeSocket: SimInputChannel, @unchecked Sendable {
  let events: AsyncStream<SimSocketEvent>
  private let continuation: AsyncStream<SimSocketEvent>.Continuation
  private let lock = NSLock()
  private var sentPayloads: [String] = []
  private var isClosed = false

  init() { (events, continuation) = AsyncStream.makeStream() }

  var sent: [String] { lock.withLock { sentPayloads } }
  var closed: Bool { lock.withLock { isClosed } }
  func config(_ orientation: SimOrientation) { continuation.yield(.config(SimScreenConfig(orientation: orientation))) }

  func send(_ tag: UInt8, _ payload: OrderedJSON) { lock.withLock { sentPayloads.append(payload.stringify()) } }

  func close() {
    lock.withLock { isClosed = true }
    continuation.finish()
  }
}

/// Every fake made so far.
final class Fakes: @unchecked Sendable {
  private let lock = NSLock()
  private var madeHelpers: [FakeHelper] = []
  private var madeStreams: [FakeStream] = []
  private var madeSockets: [FakeSocket] = []
  private var logged: [String] = []
  private var booted: [String] = []
  var repairOk = true
  /// Helpers made from now on wait for `release()` in `stop`.
  var holdStops = false
  let clock = ManualClock()

  var helpers: [FakeHelper] { lock.withLock { madeHelpers } }
  var streams: [FakeStream] { lock.withLock { madeStreams } }
  var sockets: [FakeSocket] { lock.withLock { madeSockets } }
  var logs: [String] { lock.withLock { logged } }
  var boots: [String] { lock.withLock { booted } }

  func makeStream() -> FakeStream {
    let stream = FakeStream()
    lock.withLock { madeStreams.append(stream) }
    return stream
  }

  func makeSocket() -> FakeSocket {
    let socket = FakeSocket()
    lock.withLock { madeSockets.append(socket) }
    return socket
  }

  func deps(
    listDevices: (@Sendable () async throws -> [SimRuntimeGroup]?)? = nil
  ) -> SimulatorHostDeps {
    SimulatorHostDeps(
      listDevices: listDevices ?? { devices() },
      boot: { [self] udid in lock.withLock { booted.append(udid) } },
      deviceHubHoldsInput: { _ in false },
      startHelper: { [self] _, _ in
        let helper = lock.withLock { FakeHelper(fakes: self, holdStop: holdStops) }
        lock.withLock { madeHelpers.append(helper) }
        return helper
      },
      repairInput: { [self] _ in repairOk },
      idleStopMs: idleMs, reconnectMs: 500, sleep: { [clock] in try await clock.sleep($0) }, lang: { .zh },
      log: { [self] line in lock.withLock { logged.append(line) } })
  }
}

private func devices(_ state: SimDeviceState = .booted) -> [SimRuntimeGroup] {
  [
    SimRuntimeGroup(
      runtime: "iOS 26.3", devices: [SimDevice(udid: udid, name: "iPhone 17 Pro", state: state, runtime: "iOS 26.3")])
  ]
}

final class TestViewer: SimViewer, @unchecked Sendable {
  private let lock = NSLock()
  private var seenScreens: [SimulatorScreen] = []
  private var seenFrames: [Data] = []

  var screens: [SimulatorScreen] { lock.withLock { seenScreens } }
  var frames: [Data] { lock.withLock { seenFrames } }
  var last: SimulatorScreen? { screens.last }

  func screen(_ screen: SimulatorScreen) { lock.withLock { seenScreens.append(screen) } }
  func frame(_ jpeg: Data) { lock.withLock { seenFrames.append(jpeg) } }
}

/// Advances past the reconnect wait once it is scheduled.
private func reconnect(_ fakes: Fakes) async {
  await eventually("a timer") { fakes.clock.pending > 0 }
  fakes.clock.advance(500)
}

@Suite struct SimulatorHostTests {
  @Test func startsOneHelperPerDeviceReadsFramesWhileShownAndGoesLiveOnTheFirst() async {
    let fakes = Fakes()
    let host = await SimulatorHost(deps: fakes.deps())
    let a = TestViewer()
    let b = TestViewer()
    await host.show(a, udid: udid)
    await host.show(b, udid: udid)
    await eventually("a stream") { fakes.streams.count == 1 }
    #expect(fakes.helpers.count == 1)
    fakes.streams[0].frame(jpeg)
    await eventually("live") { a.last?.phase == .live }
    #expect(a.frames == [jpeg])
    await eventually("b's frame") { b.frames == [jpeg] }
  }

  @Test func stopsReadingWhenTheLastViewerHidesAndTheHelperAnIdlePeriodLater() async {
    let fakes = Fakes()
    let host = await SimulatorHost(deps: fakes.deps())
    let a = TestViewer()
    let b = TestViewer()
    await host.show(a, udid: udid)
    await host.show(b, udid: udid)
    await eventually("a stream") { fakes.streams.count == 1 }
    await host.hide(a)
    #expect(!fakes.streams[0].stopped)
    await host.hide(b)
    #expect(fakes.streams[0].stopped)
    await eventually("the idle timer") { fakes.clock.pending == 1 }
    fakes.clock.advance(idleMs - 1)
    await settle()
    #expect(fakes.helpers[0].stopCount == 0)
    fakes.clock.advance(1)
    await eventually("the helper stopped") { fakes.helpers[0].stopCount == 1 }
    #expect(fakes.sockets[0].closed)
  }

  @Test func keepsTheHelperWhenShownAgainWithinTheIdlePeriod() async {
    let fakes = Fakes()
    let host = await SimulatorHost(deps: fakes.deps())
    let a = TestViewer()
    await host.show(a, udid: udid)
    await eventually("a stream") { fakes.streams.count == 1 }
    await host.hide(a)
    await eventually("the idle timer") { fakes.clock.pending == 1 }
    fakes.clock.advance(idleMs / 2)
    await host.show(a, udid: udid)
    await eventually("the idle timer cancelled") { fakes.clock.pending == 0 }
    fakes.clock.advance(idleMs)
    await settle()
    #expect(fakes.helpers.count == 1)
    #expect(fakes.helpers[0].stopCount == 0)
    // A new stream for the new show; the old one stays stopped.
    #expect(fakes.streams.map(\.stopped) == [true, false])
  }

  @Test func bootsAShutDownDeviceBeforeStartingItsHelper() async {
    let fakes = Fakes()
    let host = await SimulatorHost(deps: fakes.deps(listDevices: { devices(.shutdown) }))
    let a = TestViewer()
    await host.show(a, udid: udid)
    await eventually("a helper") { fakes.helpers.count == 1 }
    #expect(fakes.boots == [udid])
    // (Later updates in the same phase, such as the Device Hub check, are folded.)
    let phases = a.screens.map(\.phase).enumerated().filter {
      $0.offset == 0 || a.screens[$0.offset - 1].phase != $0.element
    }
    #expect(phases.map(\.element) == [.connecting, .booting, .connecting])
  }

  @Test func failsWithMissingWhenNotListedAndHelperCopyLoggedWhenSimctlFails() async {
    let fakes = Fakes()
    let missing = await SimulatorHost(deps: fakes.deps(listDevices: { [] }))
    let a = TestViewer()
    await missing.show(a, udid: udid)
    await eventually("failed") { a.last?.phase == .failed }
    #expect(a.last?.error == "找不到这台模拟器")

    let broken = await SimulatorHost(deps: fakes.deps(listDevices: { throw SimulatorError("simctl timed out") }))
    let b = TestViewer()
    await broken.show(b, udid: udid)
    await eventually("failed") { b.last?.phase == .failed }
    #expect(b.last?.error == "没能连接到模拟器")
    #expect(fakes.logs.contains { $0.contains("simctl timed out") })
    #expect(fakes.helpers.isEmpty)
  }

  @Test func reconnectsALostStreamFailsAfterFiveLossesAndRetriesInFullWhenShownAgain() async {
    let fakes = Fakes()
    let host = await SimulatorHost(deps: fakes.deps())
    let a = TestViewer()
    await host.show(a, udid: udid)
    await eventually("a stream") { fakes.streams.count == 1 }
    for i in 0..<5 {
      fakes.streams.last?.end("reset")
      await reconnect(fakes)
      await eventually("stream \(i + 2)") { fakes.streams.count == i + 2 }
    }
    #expect(fakes.streams.count == 6)
    #expect(a.last?.phase == .connecting)
    fakes.streams.last?.end("reset")
    await eventually("failed") { a.last?.phase == .failed }
    #expect(a.last?.error == "模拟器已关闭")
    await eventually("the helper stopped") { fakes.helpers[0].stopCount > 0 }

    // 重新连接: a new helper, and its first lost stream is reconnected rather than failing at once.
    await host.show(a, udid: udid)
    await eventually("a second helper") { fakes.helpers.count == 2 && fakes.streams.count == 7 }
    fakes.streams.last?.end("reset")
    await reconnect(fakes)
    await eventually("a new stream") { fakes.streams.count == 8 }
    #expect(a.last?.phase == .connecting)
    #expect(fakes.streams.last?.stopped == false)
  }

  @Test func failsWithStoppedWhenItsHelperExitsOnItsOwn() async {
    let fakes = Fakes()
    let host = await SimulatorHost(deps: fakes.deps())
    let a = TestViewer()
    await host.show(a, udid: udid)
    await eventually("a helper") { fakes.helpers.count == 1 && fakes.streams.count == 1 }
    fakes.helpers[0].exit()
    await eventually("failed") { a.last?.phase == .failed }
    #expect(a.last?.error == "模拟器已关闭")
  }

  @Test func stopsAHelperThatFinishedStartingAfterTheDeviceWasStopped() async {
    let fakes = Fakes()
    let gate = Gate()
    let host = await SimulatorHost(
      deps: fakes.deps(listDevices: {
        await gate.wait()
        return devices()
      }))
    let a = TestViewer()
    await host.show(a, udid: udid)
    await host.stopAll()
    await gate.open()
    await eventually("the late helper stopped") { fakes.helpers.count == 1 && fakes.helpers[0].stopCount > 0 }
    await settle()
    #expect(fakes.streams.isEmpty)
  }

  @Test func restartsTheHelperAfterRepairInputWhileShown() async {
    let fakes = Fakes()
    let host = await SimulatorHost(deps: fakes.deps())
    let a = TestViewer()
    await host.show(a, udid: udid)
    await eventually("a stream") { fakes.streams.count == 1 }
    let session = await host.of(a)
    #expect(await session?.repairInput() == true)
    #expect(fakes.helpers[0].stopCount > 0)
    await eventually("a new helper and stream") { fakes.helpers.count == 2 && fakes.streams.count == 2 }
  }

  @Test func aRepairStartsNoSecondHelperWhileTheOldOneIsStillDying() async {
    let fakes = Fakes()
    fakes.holdStops = true
    let host = await SimulatorHost(deps: fakes.deps())
    let a = TestViewer()
    await host.show(a, udid: udid)
    await eventually("a stream") { fakes.streams.count == 1 }
    let session = await host.of(a)
    let repaired = Task { await session?.repairInput() }
    await eventually("the old helper is stopping") { fakes.helpers[0].stopCount == 1 }
    // Another view of the same device while the old helper has not exited yet.
    await host.show(TestViewer(), udid: udid)
    await settle()
    #expect(fakes.helpers.count == 1)
    fakes.helpers[0].release()
    #expect(await repaired.value == true)
    await eventually("one new helper and stream") { fakes.helpers.count == 2 && fakes.streams.count == 2 }
    await settle()
    #expect(fakes.helpers.count == 2)
  }

  @Test func sendsInputToTheHelperOfTheShownDevice() async {
    let fakes = Fakes()
    let host = await SimulatorHost(deps: fakes.deps())
    let a = TestViewer()
    await host.show(a, udid: udid)
    await eventually("a socket") { fakes.sockets.count == 1 }
    let session = await host.of(a)
    await session?.touch(SimTouch(phase: .begin, x: 0.5, y: 0.5, edge: 0)!)
    await session?.key(.down, usage: 4)
    await session?.rotate()
    #expect(
      fakes.sockets[0].sent == [
        #"{"type":"begin","x":0.5,"y":0.5}"#, #"{"type":"down","usage":4}"#, #"{"orientation":"landscape_right"}"#,
      ])
    // The socket's config turns the device; rotation goes on from there.
    fakes.sockets[0].config(.landscapeRight)
    await eventually("turned") { a.last?.orientation == .landscapeRight }
    await session?.rotate()
    #expect(fakes.sockets[0].sent.last == #"{"orientation":"portrait_upside_down"}"#)
    await host.hide(a)
    #expect(await host.of(a) == nil)
  }
}

/// A one-shot latch for a fake that should wait.
actor Gate {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    if isOpen { return }
    await withCheckedContinuation { waiters.append($0) }
  }

  func open() {
    isOpen = true
    for waiter in waiters { waiter.resume() }
    waiters = []
  }
}

@Suite struct SimulatorServiceTests {
  private func tempDir() throws -> String {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("tr-sim-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.resolvingSymlinksInPath().path
  }

  @Test func listsShowsRemembersAndFeedsFrames() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let fakes = Fakes()
    let service = await SimulatorService(userData: dir, deps: fakes.deps())
    #expect(try await service.list() == .devices(runtimes: devices(), lastUdid: nil))

    let feed = SimulatorFeed()
    await service.show(feed, udid: "booted")
    #expect(fakes.logs.contains("[simulator] show: not a simulator udid"))
    await service.show(feed, udid: udid)
    #expect(try await service.list() == .devices(runtimes: devices(), lastUdid: udid))
    #expect(try String(contentsOfFile: dir + "/simulator.json", encoding: .utf8) == #"{"lastUdid":"\#(udid)"}"#)

    await eventually("a stream") { fakes.streams.count == 1 }
    var frames = feed.frames.makeAsyncIterator()
    fakes.streams[0].frame(jpeg)
    #expect(await frames.next() == jpeg)
    // A newer frame replaces one the view has not taken.
    fakes.streams[0].frame(Data([1]))
    fakes.streams[0].frame(Data([2]))
    await settle()
    #expect(await frames.next() == Data([2]))

    await service.touch(feed, SimTouch(phase: .end, x: 1, y: 0, edge: 3)!)
    await service.key(feed, .up, usage: 0xE8)
    await service.home(feed)
    #expect(fakes.sockets[0].sent == [#"{"type":"end","x":1,"y":0,"edge":3}"#, #"{"button":"home"}"#])

    await service.hide(feed)
    #expect(await frames.next() == nil)
    var screens = feed.screens.makeAsyncIterator()
    #expect(await screens.next() == .some(nil))
    #expect(await service.repairInput(feed) == false)
  }

  @Test func listsNoXcodeAndRethrowsASimctlFailure() async throws {
    let fakes = Fakes()
    let none = await SimulatorService(userData: "/nonexistent", deps: fakes.deps(listDevices: { nil }))
    #expect(try await none.list() == .noXcode)
    let broken = await SimulatorService(
      userData: "/nonexistent", deps: fakes.deps(listDevices: { throw SimulatorError("bad json") }))
    await #expect(throws: SimulatorError("bad json")) { try await broken.list() }
    #expect(fakes.logs.contains("[simulator] simctl list: bad json"))
  }
}
