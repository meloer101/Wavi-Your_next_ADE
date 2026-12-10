// Keeping the Mac awake (src/main/keep-awake.ts): the calls of Vectors/keep-awake.json
// (src/main/keep-awake.vectors.test.ts) on a fake blocker, and one real IOKit assertion of the test's own, created and
// released.
import Foundation
import IOKit.pwr_mgt
import Synchronization
import Testing

@testable import WaviCore
@testable import WaviKit

private let vectors: JSONValue = {
  let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../WaviKitTests/Vectors/keep-awake.json").standardized
  guard let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
    fatalError("keep-awake.json is missing")
  }
  return value
}()

@Test func callsMatchTheTS() {
  for item in vectors.array ?? [] {
    let calls = Mutex<[String]>([])
    let next = Mutex<UInt32>(1)
    let keepAwake = KeepAwake(
      PowerBlocker(
        start: {
          let id = next.withLock { n in
            defer { n += 1 }
            return n
          }
          calls.withLock { $0.append("start \(id)") }
          return id
        },
        stop: { id in calls.withLock { $0.append("stop \(id)") } }))
    let sets = item["sets"]?.array?.compactMap(\.bool) ?? []
    for on in sets { keepAwake.set(on) }
    #expect(calls.withLock { $0 } == item["calls"]?.array?.compactMap(\.string), "\(sets)")
  }
}

/// This process's assertions named `PowerBlocker.assertionName`, of the idle-sleep type.
private func ownAssertions() -> Int {
  var byProcess: Unmanaged<CFDictionary>?
  guard IOPMCopyAssertionsByProcess(&byProcess) == kIOReturnSuccess,
    let all = byProcess?.takeRetainedValue() as? [NSNumber: [[String: Any]]]
  else { return 0 }
  let mine = all[NSNumber(value: getpid())] ?? []
  return mine.filter {
    $0[kIOPMAssertionNameKey] as? String == PowerBlocker.assertionName
      && $0[kIOPMAssertionTypeKey] as? String == kIOPMAssertionTypePreventUserIdleSystemSleep
  }.count
}

@Test func aRealAssertionIsTakenAndReleased() {
  let keepAwake = KeepAwake()
  keepAwake.set(true)
  keepAwake.set(true)
  #expect(keepAwake.isOn)
  #expect(ownAssertions() == 1)
  keepAwake.set(false)
  #expect(!keepAwake.isOn)
  #expect(ownAssertions() == 0)
}
