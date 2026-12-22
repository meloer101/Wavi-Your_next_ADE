import Testing

@testable import WaviKit

@Suite struct ToolbarRoomTests {
  /// Wide to narrow: the tools' words go first, then the other tabs' titles.
  @Test func narrowing() {
    #expect(ToolbarRoom.fitting(width: 940, tabs: 160) == .full)
    #expect(ToolbarRoom.fitting(width: 780, tabs: 486) == .symbols)
    #expect(ToolbarRoom.fitting(width: 600, tabs: 486) == .glyphs)
  }

  @Test func exactFitKeepsTheWords() {
    #expect(ToolbarRoom.fitting(width: 160 + ToolbarRoom.tools, tabs: 160) == .full)
    #expect(ToolbarRoom.fitting(width: 160 + ToolbarRoom.bareTools, tabs: 160) == .symbols)
  }
}
