// The path rules of a card's files (PRD F9 v1.275), from src/main/tasks/attachments.ts: the store copies each file into
// the card's own folder, `<userData>/task-attachments/<taskId>/`, and the card keeps the copies' paths. WaviCore's
// TaskAttachments does the copying; these are the parts that only look at strings (node:path is NodePath).

public enum TaskAttachmentPaths {
  /// `attachmentsRoot`: `join(userData, 'task-attachments')`.
  public static func root(userData: String) -> String { NodePath.join(userData, "task-attachments") }

  /// `isCardFolder`: whether `dir` is one card's folder, directly under the root. What a leader's `--add-dir` may name.
  public static func isCardFolder(userData: String, _ dir: String) -> Bool {
    isResolved(dir) && NodePath.dirname(dir).utf16.elementsEqual(root(userData: userData).utf16)
  }

  /// A card's folder. A card id is the store's own UUID; anything else (an undone card's id comes from the page) names
  /// no folder: `/^[A-Za-z0-9_-]{1,128}$/`.
  public static func folder(root: String, taskId: String) -> String? {
    JSCheck.matches(taskId, all: JSCheck.alnum(or: "_-"), min: 1, max: 128) ? NodePath.join(root, taskId) : nil
  }

  /// `owns`: whether `path` is a file directly in the card's folder.
  public static func owns(root: String, taskId: String, path: String) -> Bool {
    guard let folder = folder(root: root, taskId: taskId) else { return false }
    return isResolved(path) && NodePath.dirname(path).utf16.elementsEqual(folder.utf16)
  }

  /// `freeName`: `name`, or `name-2`, `name-3` … before its extension while taken (the disk is case-insensitive).
  /// `taken` holds the lowercased names given so far, as UTF-16 units (JavaScript's Set compares those).
  public static func freeName(_ name: String, taken: inout Set<[UInt16]>) -> String {
    let ext = NodePath.extname(name)
    let stem = name.jsSlice(0, name.utf16.count - ext.utf16.count)
    var free = name
    var n = 2
    while taken.contains(Array(free.lowercased().utf16)) {
      free = "\(stem)-\(n)\(ext)"
      n += 1
    }
    taken.insert(Array(free.lowercased().utf16))
    return free
  }

  /// Whether `path` is what `path.resolve` makes of it: absolute, without `.`, `..`, repeated or trailing slashes.
  static func isResolved(_ path: String) -> Bool {
    NodePath.isAbsolute(path) && NodePath.resolve([path]).utf16.elementsEqual(path.utf16)
  }
}
