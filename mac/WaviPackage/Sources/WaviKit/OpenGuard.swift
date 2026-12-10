// What 用默认应用打开 (a sent file's menu, PRD F23) will not hand to the system, because opening it would run it
// (src/main/open-guard.ts; PRD §6.21). The caller stats the file (following links) and asks about the path as given
// and its real path.
import Foundation

public enum OpenGuard {
  static let programExtensions: Set<String> = [
    ".app", ".command", ".tool", ".terminal", ".workflow", ".scpt", ".applescript", ".pkg", ".sh",
  ]

  /// `opensAsProgram`: an app bundle, a script or installer by its name, or a file with an execute bit (`mode`, as
  /// stat gives it).
  public static func opensAsProgram(_ path: String, isDirectory: Bool, mode: UInt32) -> Bool {
    let ext = NodePath.extname(path).lowercased()
    if programExtensions.contains(where: { $0.jsEquals(ext) }) { return true }
    return !isDirectory && mode & 0o111 != 0
  }
}
