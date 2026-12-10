// serve-sim's wire format (PRD F17 · iOS 模拟器), the pure parts of src/main/simulator/{helper,stream,remembered}.ts and
// src/shared/simulator.ts's MJPEG parser (PRD §6.21): the helper's launch arguments and endpoint line, the MJPEG
// stream split into JPEG frames, the input socket's [tag][JSON] frames and the remembered device. The HTTP response
// decoding is Swift's own (the TS reads the body through fetch). Replayed by Tests/WaviKitTests/SimulatorTests.swift.
import Foundation

// MARK: - MJPEG

/// Splits a `multipart/x-mixed-replace` body into its JPEG parts, fed chunk by chunk as they arrive. Each part is
/// `--<boundary>\r\n<headers>\r\n\r\n<Content-Length bytes>`; bytes before a boundary are skipped, and a part without a
/// usable Content-Length is dropped (the parser looks for the next boundary).
public struct MjpegParser: Sendable {
  /// A part larger than this is not a simulator frame (a 2622-high screen is ~0.4 MB): the parser resyncs.
  public static let maxFrameBytes = 16 * 1024 * 1024
  static let maxHeaderBytes = 1024

  /// Bytes before a part's body: where the next boundary and header are looked for (small).
  private var pending: [UInt8] = []
  /// The current part's body, allocated once from its Content-Length and filled as chunks arrive.
  private var body: [UInt8]?
  private var filled = 0

  public init() {}

  public mutating func push(_ chunk: [UInt8]) -> [[UInt8]] {
    var frames: [[UInt8]] = []
    var input = chunk[...]
    while true {
      if body != nil {
        // Each body byte is copied exactly once, however small the chunks (a frame is ~350 KB).
        let take = min(input.count, body!.count - filled)
        body!.withUnsafeMutableBufferPointer { out in
          input.prefix(take).withUnsafeBufferPointer { src in
            if let base = src.baseAddress, take > 0 {
              (out.baseAddress! + filled).update(from: base, count: take)
            }
          }
        }
        filled += take
        input = input.dropFirst(take)
        if filled < body!.count { break }
        frames.append(body!)
        body = nil
        if input.isEmpty { break }
      }
      pending.append(contentsOf: input)
      guard let start = Self.index(of: [45, 45], in: pending, from: 0) else {
        // Keep a trailing "-" that may start the next boundary.
        pending = Array(pending.suffix(1))
        break
      }
      guard let end = Self.index(of: [13, 10, 13, 10], in: pending, from: start) else {
        if pending.count - start > Self.maxHeaderBytes {
          input = pending[(start + 2)...]
          pending = []
          continue
        }
        pending = Array(pending[start...])
        break
      }
      let n = Self.contentLength(String(decoding: pending[start..<end], as: UTF8.self))
      let valid = n.map { $0 > 0 && $0 <= Self.maxFrameBytes } ?? false
      input = pending[(valid ? end + 4 : start + 2)...]
      let rest = Array(input)
      pending = []
      input = rest[...]
      if valid {
        body = [UInt8](repeating: 0, count: n!)
        filled = 0
      }
      if input.isEmpty && body == nil { break }
    }
    return frames
  }

  static func index(of needle: [UInt8], in haystack: [UInt8], from: Int) -> Int? {
    guard haystack.count >= needle.count else { return nil }
    var i = max(0, from)
    while i <= haystack.count - needle.count {
      if haystack[i] == needle[0] && haystack[i + 1] == needle[1]
        && (needle.count == 2 || (haystack[i + 2] == needle[2] && haystack[i + 3] == needle[3]))
      {
        return i
      }
      i += 1
    }
    return nil
  }

  /// `/\r\ncontent-length:\s*(\d+)/i` on the part's header: the first match's digits as a number (nil without one;
  /// past Int's range counts as too large).
  static func contentLength(_ header: String) -> Int? {
    let units = Array(header.utf16)
    let name = Array("\r\ncontent-length:".utf16)
    var at = 0
    while at + name.count <= units.count {
      var matches = true
      for j in 0..<name.count where asciiLower(units[at + j]) != name[j] {
        matches = false
        break
      }
      if matches {
        var i = at + name.count
        while i < units.count && JSText.isWhitespace(units[i]) { i += 1 }
        let digitsStart = i
        while i < units.count && (0x30...0x39).contains(units[i]) { i += 1 }
        if i > digitsStart {
          let digits = units[digitsStart..<i].drop { $0 == 0x30 }
          if digits.count > 18 { return Int.max }
          return digits.reduce(0) { $0 * 10 + Int($1 - 0x30) }
        }
      }
      at += 1
    }
    return nil
  }

  private static func asciiLower(_ unit: UInt16) -> UInt16 { (0x41...0x5A).contains(unit) ? unit + 0x20 : unit }
}

// MARK: - HTTP response (Swift's reading of the stream; the TS has fetch)

/// An HTTP/1.1 response read off a socket chunk by chunk: the status line and headers, then the body, de-chunked when
/// it is `Transfer-Encoding: chunked` (Node's http server sends a stream without a length that way).
public struct HttpBodyReader: Sendable {
  public enum Failure: Error, Equatable, Sendable {
    /// Not an HTTP response, or a broken chunk framing.
    case malformed
    /// `stream answered <status>` (fetch's `!response.ok`).
    case status(Int)
  }

  static let maxHeadBytes = 64 * 1024

  private var head: [UInt8] = []
  private var headDone = false
  private var chunked = false
  /// Chunked: bytes of the current chunk still to pass on; nil while a chunk-size line is read.
  private var chunkLeft: Int?
  /// Chunked: the bytes of a size line or of a chunk's trailing CRLF read so far.
  private var line: [UInt8] = []
  private var awaitingCRLF = false
  private var finished = false

  public init() {}

  /// The body bytes in `bytes`; throws on a response that is not a 2xx or that breaks HTTP framing.
  public mutating func push(_ bytes: [UInt8]) throws(Failure) -> [UInt8] {
    var input = bytes[...]
    if !headDone {
      head.append(contentsOf: input)
      guard let end = MjpegParser.index(of: [13, 10, 13, 10], in: head, from: 0) else {
        if head.count > Self.maxHeadBytes { throw .malformed }
        return []
      }
      try readHead(String(decoding: head[..<end], as: UTF8.self))
      headDone = true
      input = head[(end + 4)...]
      head = []
    }
    return chunked ? try dechunk(input) : Array(input)
  }

  private mutating func readHead(_ text: String) throws(Failure) {
    let lines = text.components(separatedBy: "\r\n")
    let status = lines[0].split(separator: " ", maxSplits: 2)
    guard status.count >= 2, status[0].hasPrefix("HTTP/1."), let code = Int(status[1]) else { throw .malformed }
    guard (200...299).contains(code) else { throw .status(code) }
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      if line[..<colon].lowercased() == "transfer-encoding",
        line[line.index(after: colon)...].lowercased().contains("chunked")
      {
        chunked = true
      }
    }
  }

  private mutating func dechunk(_ input: ArraySlice<UInt8>) throws(Failure) -> [UInt8] {
    var out: [UInt8] = []
    var input = input
    while !input.isEmpty && !finished {
      if awaitingCRLF {
        line.append(input.removeFirst())
        if line.count == 2 {
          guard line == [13, 10] else { throw .malformed }
          line = []
          awaitingCRLF = false
        }
      } else if let left = chunkLeft {
        let take = min(left, input.count)
        out.append(contentsOf: input.prefix(take))
        input = input.dropFirst(take)
        chunkLeft = left - take == 0 ? nil : left - take
        if left - take == 0 { awaitingCRLF = true }
      } else {
        let byte = input.removeFirst()
        line.append(byte)
        if line.count > 1024 { throw .malformed }
        guard line.count >= 2, line.suffix(2) == [13, 10] else { continue }
        let size = String(decoding: line.dropLast(2), as: UTF8.self)
        let hex = size.split(separator: ";", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) }
        guard let hex, !hex.isEmpty, hex.count <= 8, let n = Int(hex, radix: 16) else { throw .malformed }
        line = []
        if n == 0 {
          finished = true
        } else {
          chunkLeft = n
        }
      }
    }
    return out
  }
}

// MARK: - Input socket

/// Input tags of serve-sim's /ws protocol (src/device-session.ts handleHidMessage).
public enum HidTag {
  public static let touch: UInt8 = 0x03
  public static let button: UInt8 = 0x04
  public static let key: UInt8 = 0x06
  public static let orientation: UInt8 = 0x07
  public static let scroll: UInt8 = 0x0B
}

/// The helper's /ws message carrying the screen's `{ width, height, orientation }`; only the orientation is read.
public struct SimScreenConfig: Sendable, Equatable {
  public var orientation: SimOrientation

  public init(orientation: SimOrientation) { self.orientation = orientation }
}

public enum SimWire {
  static let configTag: UInt8 = 0x82

  /// `parseConfigMessage`: a [0x82][JSON] message with finite `width` and `height`; an unknown orientation reads as
  /// portrait.
  public static func parseConfigMessage(_ data: [UInt8]) -> SimScreenConfig? {
    guard data.count >= 2, data[0] == configTag else { return nil }
    // TextDecoder drops a leading byte order mark.
    var text = String(decoding: data.dropFirst(), as: UTF8.self)
    if text.unicodeScalars.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() }
    guard let value = OrderedJSON.parse(text)?.object,
      let width = value["width"]?.number, let height = value["height"]?.number, width.isFinite, height.isFinite
    else { return nil }
    let orientation = value["orientation"]?.string.flatMap(SimOrientation.init(rawValue:)) ?? .portrait
    return SimScreenConfig(orientation: orientation)
  }

  /// `encodeHid`: the tag, then the payload's JSON.
  public static func encodeHid(_ tag: UInt8, _ payload: OrderedJSON) -> [UInt8] {
    [tag] + Array(payload.stringify().utf8)
  }

  /// A touch's payload: `{ type, x, y }`, plus `edge` when it is not 0.
  public static func touchPayload(_ touch: SimTouch) -> OrderedJSON {
    .fields([
      ("type", .string(touch.phase.rawValue)), ("x", .number(touch.x)), ("y", .number(touch.y)),
      ("edge", touch.edge != 0 ? .number(Double(touch.edge)) : nil),
    ])
  }

  public static func scrollPayload(_ scroll: SimScroll) -> OrderedJSON {
    .fields([
      ("dx", .number(scroll.dx)), ("dy", .number(scroll.dy)), ("x", .number(scroll.x)), ("y", .number(scroll.y)),
    ])
  }

  public static func keyPayload(_ phase: SimKeyPhase, usage: Int) -> OrderedJSON {
    .fields([("type", .string(phase.rawValue)), ("usage", .number(Double(usage)))])
  }

  public static let homePayload = OrderedJSON.fields([("button", .string("home"))])

  public static func orientationPayload(_ orientation: SimOrientation) -> OrderedJSON {
    .fields([("orientation", .string(orientation.rawValue))])
  }
}

// MARK: - Helper process

/// Where a started helper streams and takes input.
public struct HelperEndpoints: Sendable, Equatable {
  public var streamUrl: String
  public var wsUrl: String
  public var port: Int

  public init(streamUrl: String, wsUrl: String, port: Int) {
    self.streamUrl = streamUrl
    self.wsUrl = wsUrl
    self.port = port
  }
}

public enum SimHelperLaunch {
  /// serve-sim's `dist/serve-sim.js` under `checkout ?? appPath`, `app.asar` read as `app.asar.unpacked`
  /// (`serveSimCliPath`).
  public static func cliPath(appPath: String, checkout: String?) -> String {
    let path = NodePath.join(checkout ?? appPath, "node_modules", "serve-sim", "dist", "serve-sim.js")
    let units = Array(path.utf16)
    let asar = Array("app.asar".utf16)
    var i = 0
    while i + asar.count < units.count {
      if Array(units[i..<i + asar.count]) == asar, units[i + asar.count] == 0x2F || units[i + asar.count] == 0x5C {
        return JSText.string(units[..<(i + asar.count)]) + ".unpacked" + JSText.string(units[(i + asar.count)...])
      }
      i += 1
    }
    return path
  }

  /// The `-e` code that runs the CLI with argv `[execPath, cli, ...cliArgs]` (helper.ts `launcher`): `-e` cleared from
  /// execArgv and `defaultApp` set, so the CLI reads its flags from argv[2] on. With `watchStdin`, the helper ends its
  /// whole process group once its stdin (a pipe from the app) closes: the app died without stopping it.
  public static func launcher(watchStdin: Bool) -> String {
    ([
      "const cli = process.argv[1];",
      "process.execArgv = [];",
      "process.defaultApp = true;",
    ]
      + (watchStdin
        ? [
          // The whole process group: anything serve-sim started ends with it.
          "const end = () => { try { process.kill(-process.pid, 'SIGTERM') } catch { process.kill(process.pid, 'SIGTERM') } };",
          "process.stdin.on('end', end);",
          "process.stdin.on('error', end);",
          "process.stdin.resume();",
          "process.stdin.unref?.();",
        ] : [])
      + [
        "import(require('node:url').pathToFileURL(cli).href).catch((e) => { console.error(e); process.exit(1); });"
      ]).joined(separator: "\n")
  }

  /// The helper's arguments: the CLI in the foreground on 127.0.0.1:`port`, ending with the simulator.
  public static func startArgs(cliPath: String, udid: String, port: Int) -> [String] {
    [
      "-e", launcher(watchStdin: true), cliPath, "--no-preview", udid, "--port", String(port), "--host", "127.0.0.1",
      "--quiet", "--exit-on-simulator-shutdown",
    ]
  }

  /// `serve-sim repair-input -d <udid>`.
  public static func repairArgs(cliPath: String, udid: String) -> [String] {
    ["-e", launcher(watchStdin: false), cliPath, "repair-input", "-d", udid]
  }

  /// The helper's JSON line, accepted only when both URLs point at this machine's loopback on its port and name the
  /// device. The URLs are read with Foundation's URL parser, not WHATWG's: a host spelled other than `127.0.0.1`
  /// (`127.1`) that WHATWG would normalise is refused here.
  public static func parseHelperLine(_ line: String, udid: String) -> HelperEndpoints? {
    guard let value = OrderedJSON.parse(line)?.object, let streamUrl = value["streamUrl"]?.string,
      let wsUrl = value["wsUrl"]?.string, let port = value["port"]?.number
    else { return nil }
    func loopback(_ text: String, scheme: String) -> Bool {
      guard let url = URLComponents(string: text), url.scheme?.lowercased() == scheme, url.host == "127.0.0.1",
        let urlPort = url.port, (0...65535).contains(urlPort), urlPort != 80, Double(urlPort) == port
      else { return false }
      return url.percentEncodedPath.contains(udid)
    }
    guard loopback(streamUrl, scheme: "http"), loopback(wsUrl, scheme: "ws") else { return nil }
    return HelperEndpoints(streamUrl: streamUrl, wsUrl: wsUrl, port: Int(port))
  }

  /// `sanitizeLastUdid`: `<userData>/simulator.json`'s `lastUdid` when it is a udid.
  public static func sanitizeLastUdid(_ value: OrderedJSON?) -> String? {
    guard let udid = value?.object?["lastUdid"]?.string, Simulator.isUdid(udid) else { return nil }
    return udid
  }
}
