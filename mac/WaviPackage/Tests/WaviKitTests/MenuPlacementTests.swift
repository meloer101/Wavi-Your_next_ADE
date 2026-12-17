// MenuPlacement: where a toolbar menu opens (Figma 150A / 150B) and how ↑ / ↓ move through its rows.
import CoreGraphics
import Testing

@testable import WaviKit

struct MenuPlacementTests {
  @Test func opensUnderTheToolbarOnTheButtonsLeadingEdge() {
    let frame = MenuPlacement.frame(
      anchor: CGRect(x: 1057, y: 856, width: 113, height: 36), size: CGSize(width: 250, height: 248),
      windowWidth: 1440)
    #expect(frame == CGRect(x: 1057, y: 600, width: 250, height: 248))
  }

  @Test func flipsToTheButtonsTrailingEdgeWhenItWouldLeaveTheWindow() {
    let frame = MenuPlacement.frame(
      anchor: CGRect(x: 1396, y: 856, width: 36, height: 36), size: CGSize(width: 220, height: 200),
      windowWidth: 1440)
    #expect(frame.maxX == 1432)
    #expect(frame.maxY == 848)
  }

  @Test func staysInsideANarrowWindow() {
    let frame = MenuPlacement.frame(
      anchor: CGRect(x: 20, y: 856, width: 36, height: 36), size: CGSize(width: 220, height: 200),
      windowWidth: 200)
    #expect(frame.minX == MenuPlacement.margin)
  }

  // Full screen: the toolbar is drawn over the content, so only the item says where its bottom is. A label 24 high and
  // a glass button 36 high on the same middle line give the same top.
  @Test func topComesFromTheItemsMiddleLineWhateverItsHeight() {
    let size = CGSize(width: 220, height: 200)
    let button = MenuPlacement.frame(
      anchor: CGRect(x: 400, y: 856, width: 36, height: 36), size: size, windowWidth: 1440)
    let label = MenuPlacement.frame(
      anchor: CGRect(x: 184, y: 862, width: 84, height: 24), size: size, windowWidth: 1440)
    #expect(button.maxY == 848)
    #expect(label.maxY == 848)
  }

  @Test func arrowsSkipDisabledRowsAndWrap() {
    let enabled = [false, true, false, true]
    #expect(MenuPlacement.step(from: nil, by: 1, enabled: enabled) == 1)
    #expect(MenuPlacement.step(from: nil, by: -1, enabled: enabled) == 3)
    #expect(MenuPlacement.step(from: 1, by: 1, enabled: enabled) == 3)
    #expect(MenuPlacement.step(from: 3, by: 1, enabled: enabled) == 1)
    #expect(MenuPlacement.step(from: 1, by: -1, enabled: enabled) == 3)
  }

  @Test func noRowToMoveToWhenAllAreDisabled() {
    #expect(MenuPlacement.step(from: nil, by: 1, enabled: [false, false]) == nil)
    #expect(MenuPlacement.step(from: nil, by: 1, enabled: []) == nil)
  }
}
