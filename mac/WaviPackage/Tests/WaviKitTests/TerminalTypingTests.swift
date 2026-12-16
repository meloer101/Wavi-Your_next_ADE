// TerminalTyping against src/renderer/terminal/typing.test.ts's cases (the TS writes no vectors for it).
import Testing

@testable import WaviKit

@Test func countsKeysAndADraftUntilEnterCtrlCOrCtrlU() {
  var t = TerminalTyping()
  #expect(t.typingIn("a") == (nil, false))
  t.noteInput("a", "fix th", now: 1_000)
  #expect(t.typingIn("a") == (1_000, true))
  t.noteInput("a", "\u{1B}[D", now: 2_000)
  #expect(t.typingIn("a") == (2_000, true))
  t.noteInput("a", "e bug\r", now: 3_000)
  #expect(t.typingIn("a").draft == false)
  t.noteInput("a", "half", now: 4_000)
  t.noteInput("a", "\u{03}", now: 5_000)
  #expect(t.typingIn("a").draft == false)
}

@Test func keepsADraftOverOptionEnterBackslashEnterAndInsertedText() {
  var t = TerminalTyping()
  t.noteInput("c", "line one", now: 1_000)
  t.noteInput("c", "\u{1B}\r", now: 1_100)
  #expect(t.typingIn("c").draft)
  t.noteInput("c", "\\", now: 1_200)
  t.noteInput("c", "\r", now: 1_300)
  #expect(t.typingIn("c").draft)
  t.noteInput("c", "\r", now: 1_400)
  #expect(t.typingIn("c").draft == false)
  t.noteInserted("c", now: 2_000)
  #expect(t.typingIn("c") == (2_000, true))
}

@Test func ignoresMouseAndFocusReports() {
  var t = TerminalTyping()
  t.noteInput("b", "\u{1B}[<64;10;5M\u{1B}[<65;10;5M", now: 1_000)
  t.noteInput("b", "\u{1B}[I", now: 1_000)
  t.noteInput("b", "\u{1B}[M !!", now: 1_000)
  #expect(t.typingIn("b") == (nil, false))
}

@Test func forgetsTheSessionsThatLeftTheWorkspace() {
  var t = TerminalTyping()
  t.noteInput("gone", "x\r", now: 1_000)
  t.noteInput("kept", "y", now: 1_000)
  t.forget("gone")
  #expect(t.typingIn("gone") == (nil, false))
  #expect(t.typingIn("kept") == (1_000, true))
}

@Test func countsEnterAfterTextNotABareEnterNorANewline() {
  var t = TerminalTyping()
  t.noteInput("l", "\r", now: 1_000)
  t.noteInput("l", "\u{1B}[B\r", now: 1_100)
  #expect(t.lastSubmitIn("l") == nil)
  t.noteInput("l", "go on", now: 2_000)
  t.noteInput("l", "\u{1B}\r", now: 2_100)
  #expect(t.lastSubmitIn("l") == nil)
  t.noteInput("l", "\r", now: 3_000)
  #expect(t.lastSubmitIn("l") == 3_000)
  t.noteInput("l", "yes\r", now: 4_000)
  #expect(t.lastSubmitIn("l") == 4_000)
}

@Test func aLineSentFromOutsideTheTerminalIsTheUsersAndLeavesTheDraft() {
  var t = TerminalTyping()
  t.noteInput("p", "half", now: 1_000)
  t.noteUserLine("p", now: 2_000)
  #expect(t.lastSubmitIn("p") == 2_000)
  #expect(t.typingIn("p") == (1_000, true))
}

@Test func forgetsAClosedTerminalsLastLine() {
  var t = TerminalTyping()
  t.noteInput("gone", "x\r", now: 1_000)
  t.noteInput("kept", "y", now: 1_000)
  t.forget("gone")
  #expect(t.typingIn("gone") == (nil, false))
  #expect(t.lastSubmitIn("gone") == nil)
  #expect(t.typingIn("kept") == (1_000, true))
}
