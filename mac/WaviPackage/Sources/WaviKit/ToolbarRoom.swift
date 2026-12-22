// How much of the session's toolbar items is drawn while the right panel's own items share the row (Figma 174D, 173A
// at 560 wide): as the session column narrows, first the usage meter and the git button lose their words, then the
// tabs that are not selected lose their titles.
import Foundation

public enum ToolbarRoom: Int, Comparable, Sendable {
  /// Only the selected tab has its title; the meter and the git button are without words.
  case glyphs
  /// The usage meter and the git button are without words.
  case symbols
  case full

  public static func < (a: ToolbarRoom, b: ToolbarRoom) -> Bool { a.rawValue < b.rawValue }

  /// The meter, the git button, … and the gaps between them, with their words and without.
  static let tools = 332.0
  static let bareTools = 220.0

  /// The most that fits in `width`, the session column's; `tabs` is the tab strip's width with every title.
  public static func fitting(width: Double, tabs: Double) -> ToolbarRoom {
    if tabs + tools <= width { return .full }
    return tabs + bareTools <= width ? .symbols : .glyphs
  }
}
