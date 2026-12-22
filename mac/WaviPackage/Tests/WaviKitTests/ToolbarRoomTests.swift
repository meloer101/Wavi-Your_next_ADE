import Testing

@testable import WaviKit

@Suite struct ToolbarRoomTests {
  private func room(_ width: Double, chips: Double = 0) -> ToolbarRoom {
    ToolbarRoom.fitting(width: width, tabs: 480, shortTabs: 250, chips: chips)
  }

  /// Wide to narrow: the tools' words go first, then the other tabs' titles, then the meter.
  @Test func narrowing() {
    #expect(room(940) == .full)
    #expect(room(780) == .symbols)
    #expect(room(600) == .glyphs)
    #expect(room(360) == .bare)
  }

  @Test func exactFitKeepsTheStep() {
    #expect(room(480 + ToolbarRoom.tools) == .full)
    #expect(room(480 + ToolbarRoom.bareTools) == .symbols)
    #expect(room(250 + ToolbarRoom.bareTools) == .glyphs)
  }

  /// The row's other chips take their part of the same width.
  @Test func chipsNarrowIt() {
    #expect(room(940, chips: 138) == .symbols)
    #expect(room(600, chips: 138) == .bare)
  }
}
