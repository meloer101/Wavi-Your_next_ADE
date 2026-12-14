// Replays Vectors/simulator.json (src/shared/simulator.vectors.test.ts: simctl parsing, the geometry) and
// Vectors/simulator-main.json (src/main/simulator/simulator-main.vectors.test.ts: input value checks, the remembered
// device). Their other groups (the MJPEG parser, the helper line, [tag][JSON] frames, config messages) were the Node
// helper's wire: the app streams in-process since serve-sim's Swift is compiled in (mac/Packages/ServeSim), so no
// Swift code reads them; the TS (frozen) still writes them.
import Foundation
import Testing

@testable import WaviKit

private let shared = Vectors.load("simulator", as: JSONValue.self)
private let main = Vectors.load("simulator-main", as: JSONValue.self)

/// A vector number: NaN and the infinities are written as their names.
private func number(_ value: JSONValue?) -> Double {
  switch value {
  case .number(let n)?: return n
  case .string("NaN")?: return .nan
  case .string("Infinity")?: return .infinity
  case .string("-Infinity")?: return -.infinity
  default:
    Issue.record("not a vector number: \(String(describing: value))")
    return .nan
  }
}

private func device(_ value: JSONValue) -> SimDevice? {
  guard let udid = value["udid"]?.string, let name = value["name"]?.string,
    let state = value["state"]?.string.flatMap(SimDeviceState.init(rawValue:)), let runtime = value["runtime"]?.string
  else { return nil }
  return SimDevice(udid: udid, name: name, state: state, runtime: runtime)
}

private func groups(_ value: JSONValue?) -> [SimRuntimeGroup] {
  (value?.array ?? []).map { group in
    SimRuntimeGroup(
      runtime: group["runtime"]?.string ?? "", devices: (group["devices"]?.array ?? []).compactMap(device))
  }
}

@Test func udidsAndRuntimeNamesMatchTheTS() {
  for item in shared["isUdid"]?.array ?? [] {
    let value = item["value"]?.string ?? ""
    #expect(Simulator.isUdid(value) == item["out"]?.bool, "\(value)")
  }
  for item in shared["runtimeNames"]?.array ?? [] {
    let key = item["key"]?.string ?? ""
    #expect(Simulator.iosRuntimeName(key) == item["out"]?.string, "\(key)")
  }
}

@Test func simctlListingsMatchTheTS() {
  let listings = shared["listings"]?.array ?? []
  for item in listings {
    let out = Simulator.parseSimctlDevices(OrderedJSON.parse(item["json"]?.string ?? ""))
    #expect(out == groups(item["out"]), "\(item["name"]?.string ?? "")")
  }
  for item in shared["initial"]?.array ?? [] {
    let index = Int(item["listing"]?.number ?? 0)
    let runtimes = Simulator.parseSimctlDevices(OrderedJSON.parse(listings[index]["json"]?.string ?? ""))
    let last = item["lastUdid"]?.string
    let name = item["name"]?.string ?? ""
    #expect(Simulator.initialDevice(runtimes, lastUdid: last)?.udid == item["out"]?.string, "\(name)")
    #expect(Simulator.findDevice(runtimes, last)?.name == item["found"]?.string, "\(name)")
  }
}

@Test func geometryMatchesTheTS() {
  for item in shared["rotateRight"]?.array ?? [] {
    let from = SimOrientation(rawValue: item["from"]?.string ?? "")
    #expect(from?.rotatedRight.rawValue == item["out"]?.string)
  }
  for item in shared["displayGeometry"]?.array ?? [] {
    let orientation = SimOrientation(rawValue: item["orientation"]?.string ?? "")!
    let out = Simulator.displayGeometry(
      width: number(item["width"]), height: number(item["height"]), orientation: orientation)
    let expected = item["out"]
    if expected == .null {
      #expect(out == nil, "\(item)")
      continue
    }
    #expect(
      out?.display
        == SimSize(width: number(expected?["display"]?["width"]), height: number(expected?["display"]?["height"])))
    #expect(out?.rotation == number(expected?["rotation"]), "\(item)")
    #expect(out?.inputOrientation?.rawValue == expected?["inputOrientation"]?.string, "\(item)")
  }
  func rect(_ value: JSONValue?) -> SimRect {
    SimRect(
      x: number(value?["x"]), y: number(value?["y"]), width: number(value?["width"]), height: number(value?["height"]))
  }
  for item in shared["fitRect"]?.array ?? [] {
    let content = SimSize(width: number(item["content"]?["width"]), height: number(item["content"]?["height"]))
    #expect(Simulator.fitRect(rect(item["box"]), content) == rect(item["out"]), "\(item)")
  }
  for item in shared["normalizedPoint"]?.array ?? [] {
    let out = Simulator.normalizedPoint(
      x: number(item["point"]?["x"]), y: number(item["point"]?["y"]), in: rect(item["screen"]),
      clamp: item["clamp"]?.bool ?? false)
    if item["out"] == .null {
      #expect(out == nil, "\(item)")
    } else {
      #expect(out?.x == number(item["out"]?["x"]) && out?.y == number(item["out"]?["y"]), "\(item)")
    }
  }
  for item in shared["raw"]?.array ?? [] {
    let orientation = item["orientation"]?.string.flatMap(SimOrientation.init(rawValue:))
    let a = number(item["a"])
    let b = number(item["b"])
    let point = Simulator.rawPoint(orientation, x: a, y: b)
    let delta = Simulator.rawDelta(orientation, dx: a, dy: b)
    #expect(point.x == number(item["point"]?["x"]) && point.y == number(item["point"]?["y"]), "\(item)")
    #expect(delta.dx == number(item["delta"]?["dx"]) && delta.dy == number(item["delta"]?["dy"]), "\(item)")
    #expect(Double(Simulator.rawBottomEdge(orientation)) == item["bottomEdge"]?.number, "\(item)")
  }
}

@Test func inputChecksMatchTheTS() {
  for item in main["touches"]?.array ?? [] {
    let touch = SimTouch(
      phase: .move, x: number(item["x"]), y: number(item["y"]), edge: Int(item["edge"]?.number ?? 0))
    #expect((touch != nil) == item["ok"]?.bool, "\(item)")
  }
  for item in main["scrolls"]?.array ?? [] {
    let scroll = SimScroll(dx: number(item["dx"]), dy: number(item["dy"]), x: number(item["x"]), y: number(item["y"]))
    #expect((scroll != nil) == item["ok"]?.bool, "\(item)")
  }
  for item in main["usages"]?.array ?? [] {
    #expect(SimKey.isUsage(Int(item["usage"]?.number ?? 0)) == item["ok"]?.bool, "\(item)")
  }
}

@Test func rememberedDeviceMatchesTheTS() {
  for item in main["remembered"]?.array ?? [] {
    let json = item["json"]?.string ?? ""
    #expect(Simulator.sanitizeLastUdid(OrderedJSON.parse(json)) == item["out"]?.string, "\(json)")
  }
}

/// The payloads session.ts builds: a touch's edge only when it is not 0, keys, home and rotation.
@Test func inputPayloadsAreTheSessionsShapes() {
  #expect(
    SimWire.touchPayload(SimTouch(phase: .begin, x: 0.5, y: 0.5, edge: 0)!).stringify()
      == #"{"type":"begin","x":0.5,"y":0.5}"#)
  #expect(
    SimWire.touchPayload(SimTouch(phase: .end, x: 0, y: 1, edge: 3)!).stringify()
      == #"{"type":"end","x":0,"y":1,"edge":3}"#)
  #expect(
    SimWire.scrollPayload(SimScroll(dx: 0, dy: -0.25, x: 0.5, y: 0.5)!).stringify()
      == #"{"dx":0,"dy":-0.25,"x":0.5,"y":0.5}"#)
  #expect(SimWire.keyPayload(.down, usage: 4).stringify() == #"{"type":"down","usage":4}"#)
  #expect(SimWire.homePayload.stringify() == #"{"button":"home"}"#)
  #expect(SimWire.orientationPayload(.landscapeRight).stringify() == #"{"orientation":"landscape_right"}"#)
}

/// session.ts's failure copy.
@Test func failureTextsAreTheTSOnes() {
  #expect(SimulatorFailure.missing.text(.zh) == "找不到这台模拟器")
  #expect(SimulatorFailure.boot.text(.zh) == "模拟器没能启动")
  #expect(SimulatorFailure.helper.text(.zh) == "没能连接到模拟器")
  #expect(SimulatorFailure.stopped.text(.zh) == "模拟器已关闭")
  #expect(SimulatorFailure.missing.text(.en) == "Can't find this simulator")
  #expect(SimulatorFailure.boot.text(.en) == "The simulator didn't start")
  #expect(SimulatorFailure.helper.text(.en) == "Couldn't connect to the simulator")
  #expect(SimulatorFailure.stopped.text(.en) == "The simulator was closed")
}
