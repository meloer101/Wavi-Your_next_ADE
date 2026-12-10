// Replays Vectors/simulator.json (src/shared/simulator.vectors.test.ts: simctl parsing, the MJPEG parser, the geometry)
// and Vectors/simulator-main.json (src/main/simulator/simulator-main.vectors.test.ts: input value checks, the helper
// line, [tag][JSON] frames, config messages, the remembered device), plus the HTTP body reader the Swift
// stream adds.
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

private func bytes(hex: String) -> [UInt8] {
  var out: [UInt8] = []
  var index = hex.startIndex
  while index < hex.endIndex {
    let next = hex.index(index, offsetBy: 2)
    out.append(UInt8(hex[index..<next], radix: 16)!)
    index = next
  }
  return out
}

private func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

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

@Test func mjpegFramesMatchTheTS() {
  for item in shared["mjpeg"]?.array ?? [] {
    var parser = MjpegParser()
    let chunks = (item["chunks"]?.array ?? []).map { bytes(hex: $0.string ?? "") }
    let out = chunks.map { parser.push($0).map(hex) }
    let expected = (item["frames"]?.array ?? []).map { ($0.array ?? []).compactMap(\.string) }
    #expect(out == expected, "\(item["name"]?.string ?? "")")
  }
}

/// simulator.test.ts's native-size frame: 360 000 bytes from 16 KiB chunks, byte for byte.
@Test func mjpegAssemblesANativeSizeFrame() {
  let big = (0..<360_000).map { UInt8(($0 * 31) & 0xFF) }
  let small: [UInt8] = [0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9]
  func part(_ body: [UInt8]) -> [UInt8] {
    Array("--frame\r\nContent-Type: image/jpeg\r\nContent-Length: \(body.count)\r\n\r\n".utf8) + body + [13, 10]
  }
  let stream = part(big) + part(small)
  var parser = MjpegParser()
  var frames: [[UInt8]] = []
  for start in stride(from: 0, to: stream.count, by: 16_384) {
    frames += parser.push(Array(stream[start..<min(start + 16_384, stream.count)]))
  }
  #expect(frames == [big, small])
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

@Test func helperLinesMatchTheTS() {
  for item in main["helperLines"]?.array ?? [] {
    let out = SimHelperLaunch.parseHelperLine(item["line"]?.string ?? "", udid: item["udid"]?.string ?? "")
    let expected = item["out"]
    if expected == .null {
      #expect(out == nil, "\(item["name"]?.string ?? "")")
    } else {
      #expect(
        out
          == HelperEndpoints(
            streamUrl: expected?["streamUrl"]?.string ?? "", wsUrl: expected?["wsUrl"]?.string ?? "",
            port: Int(expected?["port"]?.number ?? 0)), "\(item["name"]?.string ?? "")")
    }
  }
  for item in main["remembered"]?.array ?? [] {
    let json = item["json"]?.string ?? ""
    #expect(SimHelperLaunch.sanitizeLastUdid(OrderedJSON.parse(json)) == item["out"]?.string, "\(json)")
  }
}

@Test func socketFramesMatchTheTS() {
  for item in main["configs"]?.array ?? [] {
    let data = (item["bytes"]?.array ?? []).map { UInt8($0.number ?? 0) }
    let out = SimWire.parseConfigMessage(data)
    #expect(out?.orientation.rawValue == item["out"]?["orientation"]?.string, "\(item["name"]?.string ?? "")")
  }
  for item in main["hid"]?.array ?? [] {
    let payload = OrderedJSON.parse(item["payload"]?.string ?? "")!
    let out = SimWire.encodeHid(UInt8(item["tag"]?.number ?? 0), payload)
    #expect(out.map(Double.init) == (item["out"]?.array ?? []).compactMap(\.number), "\(item)")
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

/// helper.ts's launcher and arguments, copied (the TS keeps them private, so they are not in the vectors).
@Test func helperArgumentsAreTheTSOnes() {
  let launcher = """
    const cli = process.argv[1];
    process.execArgv = [];
    process.defaultApp = true;
    const end = () => { try { process.kill(-process.pid, 'SIGTERM') } catch { process.kill(process.pid, 'SIGTERM') } };
    process.stdin.on('end', end);
    process.stdin.on('error', end);
    process.stdin.resume();
    process.stdin.unref?.();
    import(require('node:url').pathToFileURL(cli).href).catch((e) => { console.error(e); process.exit(1); });
    """
  let udid = "D08CB4F0-C5A9-47B3-B65E-B395108FF267"
  #expect(
    SimHelperLaunch.startArgs(cliPath: "/c/serve-sim.js", udid: udid, port: 3917) == [
      "-e", launcher, "/c/serve-sim.js", "--no-preview", udid, "--port", "3917", "--host", "127.0.0.1", "--quiet",
      "--exit-on-simulator-shutdown",
    ])
  let plain = launcher.components(separatedBy: "\n").filter { !$0.contains("stdin") && !$0.hasPrefix("const end") }
  #expect(
    SimHelperLaunch.repairArgs(cliPath: "/c/serve-sim.js", udid: udid) == [
      "-e", plain.joined(separator: "\n"), "/c/serve-sim.js", "repair-input", "-d", udid,
    ])
}

@Test func nodeMajorVersionReadsNodeVersionOutput() {
  #expect(SimNode.majorVersion("v20.11.1\n") == 20)
  #expect(SimNode.majorVersion("v18.19.0") == 18)
  #expect(SimNode.majorVersion("  v24.14.0 \n") == 24)
  #expect(SimNode.majorVersion("v100.0.0") == 100)
  for bad in ["", "v", "20.11.1", "v20", "vx.1.0", "v２０.1.0", "node v20.1.0", "v-1.0.0", "v9999999.0.0"] {
    #expect(SimNode.majorVersion(bad) == nil, "\(bad)")
  }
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
  #expect(SimulatorFailure.node.text(.zh) == "需要 Node.js 20 或更新版本才能运行 iOS 模拟器")
  #expect(SimulatorFailure.node.text(.en) == "The iOS simulator needs Node.js 20 or later")
}

@Test func httpBodyReaderDechunksAndChecksTheStatus() throws {
  let head = Array(
    "HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=frame\r\nTransfer-Encoding: chunked\r\n\r\n"
      .utf8)
  let body = head + Array("5\r\nhello\r\na;ext=1\r\n world 123\r\n0\r\n\r\n".utf8)
  for size in [1, 2, 3, 7, body.count] {
    var reader = HttpBodyReader()
    var out: [UInt8] = []
    for start in stride(from: 0, to: body.count, by: size) {
      out += try reader.push(Array(body[start..<min(start + size, body.count)]))
    }
    #expect(String(decoding: out, as: UTF8.self) == "hello world 123", "chunks of \(size)")
  }
  var plain = HttpBodyReader()
  #expect(try plain.push(Array("HTTP/1.0 200 OK\r\n\r\nraw".utf8)) == Array("raw".utf8))
  #expect(try plain.push([1, 2]) == [1, 2])
  var missing = HttpBodyReader()
  #expect(throws: HttpBodyReader.Failure.status(404)) { try missing.push(Array("HTTP/1.1 404 Not Found\r\n\r\n".utf8)) }
  var junk = HttpBodyReader()
  #expect(throws: HttpBodyReader.Failure.malformed) { try junk.push(Array("SSH-2.0\r\n\r\n".utf8)) }
  var badChunk = HttpBodyReader()
  #expect(throws: HttpBodyReader.Failure.malformed) {
    try badChunk.push(Array("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n".utf8))
  }
}
