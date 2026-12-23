// The wire codec (Protocol.swift, Wire.swift) against the JSON the TS daemon and app write (src/pty-host/protocol.ts,
// src/pty-daemon/wire.ts): frames decode, re-encode to the same JSON, and optional fields stay out when unset.
import Foundation
import Testing

@testable import WaviKit

private func object(_ data: Data) throws -> NSDictionary {
  try #require(try JSONSerialization.jsonObject(with: data.last == 0x0A ? data.dropLast() : data) as? NSDictionary)
}

/// Decodes `json` as `Message`, encodes it again and expects the same JSON object back.
private func roundTrip<Message: Codable & Equatable>(_ json: String, as type: Message.Type) throws -> Message {
  let decoded = try JSONDecoder().decode(Message.self, from: Data(json.utf8))
  let frame = try Wire.frame(decoded)
  #expect(frame.last == 0x0A)
  #expect(!frame.dropLast().contains(0x0A))
  #expect(try object(frame) == object(Data(json.utf8)))
  #expect(try JSONDecoder().decode(Message.self, from: frame.dropLast()) == decoded)
  return decoded
}

@Test(arguments: [
  #"{"type":"hello","token":"ab12","protocol":1}"#,
  #"{"type":"shutdown","killSessions":true}"#,
  #"{"type":"system-shutdown"}"#,
  #"{"type":"wake","at":1765300000000,"app":"/Applications/Wavi.app"}"#,
  #"{"type":"wake","at":null,"app":null}"#,
  #"{"type":"hook-reply","rid":7,"status":200,"body":"{}"}"#,
  #"{"type":"upgrade","path":"/Applications/Wavi.app/Contents/MacOS/WaviDaemon"}"#,
  #"{"type":"spawn","id":"s1","cwd":"~/code","command":"/bin/zsh","args":["-l","-i","-c","claude"],"env":{"TR_PORT":"3001"},"baseEnv":{"PATH":"/usr/bin"},"cols":120,"rows":40}"#,
  #"{"type":"spawn","id":"s2","cwd":"/tmp","agent":"shell","cols":80,"rows":24}"#,
  #"{"type":"write","id":"s1","data":"中文 🙂\r\u001b[A"}"#,
  #"{"type":"resize","id":"s1","cols":100,"rows":30}"#,
  #"{"type":"kill","id":"s1"}"#,
  #"{"type":"ack","id":"s1","count":32768}"#,
  #"{"type":"visible","id":"s1","visible":false}"#,
  #"{"type":"attach","id":"s1"}"#,
  #"{"type":"detach","id":"s1"}"#,
  #"{"type":"list"}"#,
  #"{"type":"killAll"}"#,
  #"{"type":"pipe-spawn","id":"g1","cwd":"/tmp","agent":"claude","command":"claude","args":["-p"]}"#,
  #"{"type":"pipe-write","id":"g1","line":"{\"type\":\"user\"}"}"#,
  #"{"type":"pipe-attach","id":"g1"}"#,
])
func clientMessagesRoundTrip(json: String) throws {
  _ = try roundTrip(json, as: ClientMessage.self)
}

@Test(arguments: [
  #"{"type":"welcome","protocol":1,"pid":42,"buildId":"0123456789ab","sessions":[{"id":"s1","pid":43,"agent":"claude"},{"id":"s2","pid":44,"exit":{"exitCode":0,"signal":1}},{"id":"g1","pid":45,"pipe":true}],"hooks":{"socketPath":"/tmp/h.sock","token":"t","permissionRelayMs":125000},"pipes":true,"spawnHelper":"/x/spawn-helper"}"#,
  #"{"type":"welcome","protocol":1,"pid":42,"buildId":"b","sessions":[],"hooks":null,"spawnHelper":null}"#,
  #"{"type":"welcome","protocol":1,"pid":42,"buildId":"b","sessions":[],"hooks":null,"pipes":true,"spawnHelper":null,"kind":"swift"}"#,
  #"{"type":"welcome","protocol":1,"pid":42,"buildId":"b","sessions":[],"hooks":null,"pipes":true,"spawnHelper":null,"kind":"swift","features":["upgrade"]}"#,
  #"{"type":"welcome","protocol":1,"pid":42,"buildId":"b","sessions":[],"hooks":null}"#,
  #"{"type":"refused","reason":"bad hello"}"#,
  #"{"type":"hook","rid":3,"sessionId":"s1","event":"Stop","agent":"claude","payload":{"a":[1,"x",true,null]}}"#,
  #"{"type":"spawned","id":"s1","pid":43}"#,
  #"{"type":"spawn-error","id":"s1","message":"posix_spawnp failed."}"#,
  #"{"type":"data","id":"s1","data":"\u001b[31m红\u001b[0m\r\n","seq":12}"#,
  #"{"type":"exit","id":"s1","exitCode":3}"#,
  #"{"type":"exit","id":"s1","exitCode":0,"signal":15}"#,
  #"{"type":"attached","id":"s1","pid":43,"seq":99,"screen":{"data":"x","cols":80,"rows":24,"modes":"\u001b[?2004h","title":"✳ Claude"},"hooks":[{"event":"Stop","agent":"claude","payload":null,"at":1765300000000}]}"#,
  #"{"type":"attached","id":"s1","pid":43,"seq":0,"screen":{"data":"","cols":80,"rows":24,"modes":""},"exit":{"exitCode":1}}"#,
  #"{"type":"attach-miss","id":"s9"}"#,
  #"{"type":"sessions","sessions":[]}"#,
  #"{"type":"pipe-spawned","id":"g1","pid":45}"#,
  #"{"type":"pipe-line","id":"g1","line":"{}","seq":4}"#,
  #"{"type":"pipe-exit","id":"g1","exitCode":1,"stderr":"boom"}"#,
  #"{"type":"pipe-attached","id":"g1","pid":45,"seq":2,"lines":["a","b"],"truncated":false,"answered":["r1"]}"#,
])
func daemonMessagesRoundTrip(json: String) throws {
  _ = try roundTrip(json, as: DaemonMessage.self)
}

@Test func unknownTypesAndMissingFieldsAreRejected() {
  for json in [#"{"type":"bogus","id":"x"}"#, #"{"type":"write","id":"x"}"#, #"{"type":"resize","cols":1,"rows":1}"#] {
    #expect(throws: (any Error).self) { try JSONDecoder().decode(ClientMessage.self, from: Data(json.utf8)) }
  }
}

@Test func optionalFieldsStayOutOfTheJSON() throws {
  let event = HostEvent.exit(id: "s1", exit: HostExit(exitCode: 0))
  #expect(try object(Wire.frame(event)) == ["type": "exit", "id": "s1", "exitCode": 0])
  let info = HostSessionInfo(id: "s1", pid: 3)
  #expect(try object(Wire.frame(info)) == ["id": "s1", "pid": 3])
  // `hooks: null` is written: the TS type is `HookEndpointInfo | null`, not optional.
  let welcome = DaemonWelcome(protocol: 1, pid: 1, buildId: "b", sessions: [], hooks: nil)
  #expect(try object(Wire.frame(DaemonMessage.welcome(welcome)))["hooks"] as? NSNull != nil)
}

@Test func welcomeFeaturesDefaultToEmptyAndStayOutOfTheOldShape() throws {
  let old =
    #"{"type":"welcome","protocol":1,"pid":42,"buildId":"b","sessions":[],"hooks":null,"pipes":true,"spawnHelper":null,"kind":"swift"}"#
  let decoded = try JSONDecoder().decode(DaemonMessage.self, from: Data(old.utf8))
  guard case .welcome(let welcome) = decoded else {
    Issue.record("not a welcome")
    return
  }
  #expect(welcome.features == [])
  #expect(try object(Wire.frame(decoded)) == object(Data(old.utf8)))
  let current = DaemonWelcome(
    protocol: 1, pid: 42, buildId: "b", sessions: [], hooks: nil, pipes: true, spawnHelper: .some(nil), kind: "swift",
    features: ["upgrade"])
  #expect(try object(Wire.frame(DaemonMessage.welcome(current)))["features"] as? [String] == ["upgrade"])
}

@Test func lineReaderSplitsFramesAcrossChunks() throws {
  var reader = LineReader()
  #expect(try reader.push(Data(#"{"a":1}"#.utf8) + Data([0x0A]) + Data(#"{"b":"中"#.utf8)) == [Data(#"{"a":1}"#.utf8)])
  // The CJK character's bytes split across two chunks.
  let rest = Array("文\"}\n\n{\"c\":3}\n".utf8)
  #expect(try reader.push(Data(rest[0..<1])) == [])
  #expect(
    try reader.push(Data(rest[1...])) == [Data(#"{"b":"中文"}"#.utf8), Data(#"{"c":3}"#.utf8)])
}

@Test func lineReaderCopiesLinesOutOfAReusedBuffer() throws {
  var reader = LineReader()
  let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 1)
  defer { buffer.deallocate() }
  func push(_ text: String) throws -> [Data] {
    let bytes = Array(text.utf8)
    buffer.copyBytes(from: bytes)
    return try reader.push(UnsafeRawBufferPointer(rebasing: buffer[0..<bytes.count]))
  }
  let first = try push("one\ntw")
  let second = try push("o\nthree\n")
  // Both reads went through the same bytes; the lines are their own.
  #expect(first.map { String(decoding: $0, as: UTF8.self) } == ["one"])
  #expect(second.map { String(decoding: $0, as: UTF8.self) } == ["two", "three"])
}

@Test func lineReaderRefusesAnOversizedFrame() {
  var reader = LineReader(maxFrameBytes: 8)
  #expect(throws: LineReader.Failure.frameTooLarge) { try reader.push(Data("0123456789".utf8)) }
}
