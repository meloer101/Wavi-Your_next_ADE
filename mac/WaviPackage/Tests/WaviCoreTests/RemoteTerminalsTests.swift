// RemoteTerminals: which phone gets which rows of a terminal (docs/prd/2026-12-22-design-phone-terminal.md).
import Testing
import WaviKit

@testable import WaviCore

private func read(_ start: Int, _ texts: [String], reset: Bool = false) -> RemoteTerminal {
  RemoteTerminal(start: start, rows: texts.map { [.init($0)] }, cols: 51, reset: reset)
}

/// `start..<end` and the rows an event carries.
private func shape(_ event: OrderedJSON) -> String {
  let data = event.object?["data"]?.object
  let rows = (data?["rows"]?.array ?? []).compactMap(\.object).map { row in
    "\(Int(row["at"]?.number ?? -1)):\(row["runs"]?.array?.first?.object?["t"]?.string ?? "")"
  }
  let reset = data?["reset"] == .bool(true) ? " anew" : ""
  return
    "\(Int(data?["start"]?.number ?? -1))..<\(Int(data?["end"]?.number ?? -1))\(reset) \(rows.joined(separator: " "))"
}

@Test func aPhoneGetsTheTerminalWholeThenOnlyTheRowsThatChanged() {
  var hub = RemoteTerminals()
  hub.show("c1", "s1", .init(cols: 51, rows: 2))
  #expect(hub.take("s1", read(0, ["a", "b"], reset: true)).map { shape($0.event) } == ["0..<2 anew 0:a 1:b"])
  #expect(hub.take("s1", read(0, ["a", "b"])).isEmpty)
  #expect(hub.take("s1", read(0, ["a", "B"])).map { shape($0.event) } == ["0..<2 1:B"])
  // The first row left the screen: it stays, the new one comes.
  #expect(hub.take("s1", read(0, ["a", "B", "c"])).map { shape($0.event) } == ["0..<3 2:c"])
  #expect(hub.take("s1", read(1, ["B"])).map { shape($0.event) } == ["0..<2 "])
  // A second phone gets it whole; the first only what changed.
  hub.show("c2", "s1", .init(cols: 40, rows: 2))
  let sends = hub.take("s1", read(1, ["x"]))
  #expect(sends.map(\.connection) == ["c1", "c2"])
  #expect(sends.map { shape($0.event) } == ["0..<2 1:x", "0..<2 anew 0:a 1:x"])
  // Nobody shows another session.
  #expect(hub.take("s2", read(0, ["z"], reset: true)).isEmpty)
}

@Test func theTerminalKeepsItsLastLinesOnly() {
  var hub = RemoteTerminals()
  hub.show("c1", "s1", .init(cols: 51, rows: 2))
  let many = (0..<700).map(String.init)
  let event = hub.take("s1", read(0, many, reset: true))[0].event
  #expect(shape(event).hasPrefix("200..<700 anew 200:200 201:201"))
  #expect(hub.take("s1", read(699, ["699", "700"])).map { shape($0.event) } == ["201..<701 700:700"])
}

@Test func theLatestPhonesSizeCountsUntilItLeaves() {
  var hub = RemoteTerminals()
  hub.show("c1", "s1", .init(cols: 51, rows: 42))
  hub.show("c2", "s1", .init(cols: 44, rows: 38))
  #expect(hub.shown == ["s1": .init(cols: 44, rows: 38)])
  hub.leave("c2")
  #expect(hub.shown == ["s1": .init(cols: 51, rows: 42)])
  hub.show("c1", "s2", .init(cols: 51, rows: 42))
  #expect(hub.shown == ["s2": .init(cols: 51, rows: 42)])
  hub.leave("c1")
  #expect(hub.shown.isEmpty)
}

@Test func aKeyIsWhatATerminalSends() {
  let names = ["esc", "tab", "shift-tab", "up", "left", "enter", "ctrl-c"]
  let keys = names.compactMap(TerminalKey.init(name:))
  #expect(keys.map(\.name) == names)
  #expect(
    keys.map { $0.bytes(application: false) } == ["\u{1b}", "\t", "\u{1b}[Z", "\u{1b}[A", "\u{1b}[D", "\r", "\u{03}"])
  #expect(TerminalKey.up.bytes(application: true) == "\u{1b}OA")
  #expect(TerminalKey(name: "ctrl-C") == nil && TerminalKey(name: "f1") == nil)
  // One character by Swift's count, and not ASCII.
  #expect(TerminalKey(name: "ctrl-b\u{301}") == nil)
}
