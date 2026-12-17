// Where a toolbar menu opens and how ↑ / ↓ move through its rows (Figma 150A / 150B): the git ⌄ menu and the … menu
// are the same glass menu, so they follow one rule. Window coordinates, y up (AppKit's).
import CoreGraphics

public enum MenuPlacement {
  /// The menu keeps this far from the window's edges.
  public static let margin: CGFloat = 8

  /// The menu's frame: its top on the toolbar's bottom edge (8 pt under the button's glass, where the system opens
  /// a toolbar menu), its leading edge on the button's; when that would cross the window's trailing edge, its
  /// trailing edge on the button's instead (the … button sits at that edge).
  public static func frame(anchor: CGRect, size: CGSize, toolbarBottom: CGFloat, windowWidth: CGFloat) -> CGRect {
    var x = anchor.minX
    if x + size.width > windowWidth - margin { x = anchor.maxX - size.width }
    x = max(margin, x)
    return CGRect(x: x, y: toolbarBottom - size.height, width: size.width, height: size.height)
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
