import Testing

@testable import WaviKit

/// Feeds the chunks and returns where the stream stands: the sequence start to replay, or nil in plain text.
private func cut(_ chunks: [String]) -> String? {
  var tail = EscapeTail()
  for chunk in chunks { tail.feed(chunk) }
  return tail.cut
}

@Test func plainTextAndWholeSequencesLeaveTheStreamInText() {
  var tail = EscapeTail()
  #expect(tail.feed("hello") == (0, true))
  tail.feed("\u{1B}[31mred\u{1B}[0m \u{1B}]0;title\u{07} \u{1B}]8;;x\u{1B}\\ \u{1B}(B 红")
  #expect(!tail.inSequence && tail.cut == nil)
}

@Test func aCutSequenceIsKeptFromItsEscape() {
  #expect(cut(["text \u{1B}[3"]) == "\u{1B}[3")
  #expect(cut(["\u{1B}[0m done \u{1B}"]) == "\u{1B}")
  #expect(cut(["\u{1B}]0;ti"]) == "\u{1B}]0;ti")
  #expect(cut(["\u{1B}]0;ti", "tle 标"]) == "\u{1B}]0;title 标")
  #expect(cut(["\u{1B}P1$r"]) == "\u{1B}P1$r")
  #expect(cut(["\u{1B}("]) == "\u{1B}(")
  // Finished in the next chunk: back in text.
  #expect(cut(["\u{1B}[3", "1mred"]) == nil)
  #expect(cut(["\u{1B}]0;ti", "tle\u{07}"]) == nil)
  #expect(cut(["\u{1B}]0;ti\u{1B}", "\\"]) == nil)
  // CAN and SUB cancel; a C0 control inside a CSI does not end it.
  #expect(cut(["\u{1B}[3\u{18}x"]) == nil)
  #expect(cut(["\u{1B}[3\r"]) == "\u{1B}[3\r")
}

@Test func theRestOfAnOpenSequenceIsMeasuredInUTF16Units() {
  var tail = EscapeTail()
  tail.feed("a\u{1B}]0;标")
  // `题` and BEL finish it; the rest is text.
  #expect(tail.feed("题\u{07}after") == (2, true))
  #expect(!tail.inSequence)

  tail.feed("\u{1B}[3")
  #expect(tail.feed("1m") == (2, true))
  tail.feed("\u{1B}[3")
  // An ESC aborts a CSI: the new sequence is not part of the old one.
  #expect(tail.feed("\u{1B}[0m") == (0, true))

  tail.feed("\u{1B}_G")
  #expect(tail.feed("still open") == (10, false))
  #expect(tail.feed("end\u{1B}\\text") == (5, true))
  #expect(!tail.inSequence)
}

@Test func aSequenceLongerThanTheLimitIsNotReplayed() {
  var tail = EscapeTail()
  tail.feed("\u{1B}]52;c;" + String(repeating: "A", count: EscapeTail.maxCut))
  #expect(tail.inSequence && tail.cut == nil)
  #expect(tail.feed("AA\u{07}rest") == (3, true))
  #expect(!tail.inSequence)
  // A new sequence after the long one is kept again.
  tail.feed("\u{1B}[1")
  #expect(tail.cut == "\u{1B}[1")
}
