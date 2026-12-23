// How much of the session's toolbar items is drawn while the right panel's own items share the row (Figma 174D, 173A
// at 560 wide). Too full a row would grow the system's » button at its trailing end and push the panel's items off
// its block, so as the session column narrows the session's items give way step by step.
import Foundation

public enum ToolbarRoom: Int, Comparable, Sendable {
  /// Only the tabs' glyphs, the git button and …; the meter and the chips are left out.
  case bare
  /// Only the selected tab has its title; the meter and the git button are without words.
  case glyphs
  /// The usage meter and the git button are without words.
  case symbols
  case full

  public static func < (a: ToolbarRoom, b: ToolbarRoom) -> Bool { a.rawValue < b.rawValue }

  /// The meter, the git button, …, the 16 the toolbar leaves between items and the strip's margin, with their words
  /// and without (measured on macOS 26).
  static let tools = 356.0
  static let bareTools = 256.0

  /// The most that fits in `width`, the session column's. `tabs` is the tab strip's width with every title,
  /// `shortTabs` with the selected one's only; `chips` what the row's other items take.
  public static func fitting(width: Double, tabs: Double, shortTabs: Double, chips: Double) -> ToolbarRoom {
    let left = width - chips
    if tabs + tools <= left { return .full }
    if tabs + bareTools <= left { return .symbols }
    return shortTabs + bareTools <= left ? .glyphs : .bare
  }
}
