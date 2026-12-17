// Where a toolbar menu opens and how ↑ / ↓ move through its rows (Figma 150A / 150B): the git ⌄ menu and the … menu
// are the same glass menu, so they follow one rule. Window coordinates, y up (AppKit's).
import CoreGraphics

public enum MenuPlacement {
  /// The menu keeps this far from the window's edges.
  public static let margin: CGFloat = 8

  /// Half the toolbar's height: 52 pt in macOS 26, its items' 36 pt glass on the middle line, 8 pt above and below.
  public static let toolbarHalfHeight: CGFloat = 26

  /// The toolbar's bottom edge, from the middle line of an item in it (any item: each one's view is centred on that
  /// line, however tall). Not the window's `contentLayoutRect`: in full screen the toolbar is drawn over the content
  /// and that rect reaches the window's top, which put the menu over the toolbar.
  public static func toolbarBottom(itemMidY: CGFloat) -> CGFloat { itemMidY - toolbarHalfHeight }

  /// The menu's frame under the toolbar item `anchor`: its top on the toolbar's bottom edge (8 pt under the item's
  /// glass, where the system opens a toolbar menu), its leading edge on the item's; when that would cross the window's
  /// trailing edge, its trailing edge on the item's instead.
  public static func frame(anchor: CGRect, size: CGSize, windowWidth: CGFloat) -> CGRect {
    var x = anchor.minX
    if x + size.width > windowWidth - margin { x = anchor.maxX - size.width }
    x = max(margin, x)
    let top = toolbarBottom(itemMidY: anchor.midY)
    return CGRect(x: x, y: top - size.height, width: size.width, height: size.height)
  }

  /// The row ↑ (`by` -1) or ↓ (+1) moves to: disabled rows are skipped and the ends wrap, as in a system menu. With no
  /// row highlighted, ↓ takes the first enabled row and ↑ the last. Nil when no row is enabled.
  public static func step(from current: Int?, by: Int, enabled: [Bool]) -> Int? {
    let count = enabled.count
    guard count > 0, enabled.contains(true) else { return nil }
    var index = current ?? (by > 0 ? -1 : count)
    for _ in 0..<count {
      index = ((index + by) % count + count) % count
      if enabled[index] { return index }
    }
    return nil
  }
}
