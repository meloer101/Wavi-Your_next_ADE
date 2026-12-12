import Testing

@testable import WaviKit

/// The launch script's marker (OSC 7771) as the app reads it from a session's output.
private func markers(_ chunks: [String]) -> [[AgentMarker?]] {
  var scanner = OscScanner(code: AgentLaunch.markerOsc, maxPayload: 64)
  return chunks.map { chunk in scanner.feed(chunk).map { AgentLaunch.parseMarker(String(decoding: $0, as: UTF16.self)) }
  }
}

@Test func markerInOneChunk() {
  #expect(markers(["hello\u{1B}]7771;exit;0\u{07}$ "]) == [[.exit(code: 0)]])
}

@Test func markerSplitAcrossChunks() {
  #expect(markers(["out\u{1B}]77", "71;exi", "t;-1\u{1B}\\", "more"]) == [[], [], [.exit(code: -1)], []])
}

@Test func missingMarkerAndOtherOscIgnored() {
  #expect(markers(["\u{1B}]0;title\u{07}\u{1B}]7771;missing\u{07}\u{1B}]7501;state=idle\u{07}"]) == [[.missing]])
}

@Test func plainOutputKeepsNothing() {
  var scanner = OscScanner(code: AgentLaunch.markerOsc, maxPayload: 64)
  #expect(scanner.feed("中文输出 without escapes").isEmpty)
  #expect(scanner.feed("\u{1B}]7771;exit;3\u{07}").count == 1)
}

@Test func overlongPayloadDropped() {
  var scanner = OscScanner(code: AgentLaunch.markerOsc, maxPayload: 8)
  #expect(scanner.feed("\u{1B}]7771;\(String(repeating: "x", count: 20))\u{07}\u{1B}]7771;missing\u{07}").count == 1)
}

@Test func otherEscapesSkippedButSplitIntroducerKept() {
  var scanner = OscScanner(code: AgentLaunch.markerOsc, maxPayload: 64)
  #expect(scanner.feed("\u{1B}[2J\u{1B}[1;1H\u{1B}]0;title\u{07}").isEmpty)
  #expect(scanner.feed("tail \u{1B}]77").isEmpty)
  #expect(scanner.feed("71;missing\u{07}").count == 1)
}
