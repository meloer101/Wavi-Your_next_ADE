// The path rules of a card's files (PRD F9 v1.275), from src/main/tasks/attachments.ts: the store copies each file into
// the card's own folder, `<userData>/task-attachments/<taskId>/`, and the card keeps the copies' paths. WaviCore's
// TaskAttachments does the copying; these are the parts that only look at strings, with node:path's POSIX semantics.

public enum TaskAttachmentPaths {
  /// `attachmentsRoot`: `join(userData, 'task-attachments')`.
  public static func root(userData: String) -> String { join(userData, "task-attachments") }

  /// `isCardFolder`: whether `dir` is one card's folder, directly under the root. What a leader's `--add-dir` may name.
  public static func isCardFolder(userData: String, _ dir: String) -> Bool {
    isResolved(dir) && dirname(dir).utf16.elementsEqual(root(userData: userData).utf16)
  }

  /// A card's folder. A card id is the store's own UUID; anything else (an undone card's id comes from the page) names
  /// no folder: `/^[A-Za-z0-9_-]{1,128}$/`.
  public static func folder(root: String, taskId: String) -> String? {
    JSCheck.matches(taskId, all: JSCheck.alnum(or: "_-"), min: 1, max: 128) ? join(root, taskId) : nil
  }

  /// `owns`: whether `path` is a file directly in the card's folder.
  public static func owns(root: String, taskId: String, path: String) -> Bool {
    guard let folder = folder(root: root, taskId: taskId) else { return false }
    return isResolved(path) && dirname(path).utf16.elementsEqual(folder.utf16)
  }

  /// `freeName`: `name`, or `name-2`, `name-3` … before its extension while taken (the disk is case-insensitive).
  /// `taken` holds the lowercased names given so far, as UTF-16 units (JavaScript's Set compares those).
  public static func freeName(_ name: String, taken: inout Set<[UInt16]>) -> String {
    let ext = extname(name)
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

  // MARK: - node:path (POSIX)

  /// `path.basename(path)`: the last part, trailing slashes ignored.
  public static func basename(_ path: String) -> String {
    let parts = path.jsSplit("/")
    return parts.last { !$0.isEmpty } ?? ""
  }

  /// `path.extname(name)` for a name without slashes: from the last dot, unless the name starts with its only dots
  /// (`.env`) or is `..`.
  static func extname(_ name: String) -> String {
    let units = Array(name.utf16)
    let dot: UInt16 = 0x2E
    var startDot = -1
    // 0: nothing before the dot yet, 1: only dots, -1: something else.
    var preDotState = 0
    for i in units.indices.reversed() {
      if units[i] == dot {
        if startDot == -1 {
          startDot = i
        } else if preDotState != 1 {
          preDotState = 1
        }
      } else if startDot != -1 {
        preDotState = -1
      }
    }
    let end = units.count
    if startDot == -1 || end == 0 || preDotState == 0 || (preDotState == 1 && startDot == end - 1 && startDot == 1) {
      return ""
    }
    return name.jsSlice(startDot, end)
  }

  /// `path.normalize(path)`.
  static func normalize(_ path: String) -> String {
    guard !path.isEmpty else { return "." }
    let absolute = path.utf16.first == 0x2F
    let trailing = path.utf16.last == 0x2F
    var out = segments(path, aboveRoot: !absolute).joined(separator: "/")
    if out.isEmpty { return absolute ? "/" : trailing ? "./" : "." }
    if trailing { out += "/" }
    return absolute ? "/" + out : out
  }

  /// `path.join(a, b)`: the non-empty parts joined, then normalized.
  static func join(_ a: String, _ b: String) -> String {
    normalize([a, b].filter { !$0.isEmpty }.joined(separator: "/"))
  }

  /// Whether `path` is what `path.resolve` makes of it: absolute, without `.`, `..`, repeated or trailing slashes.
  static func isResolved(_ path: String) -> Bool {
    guard path.utf16.first == 0x2F else { return false }
    return ("/" + segments(path, aboveRoot: false).joined(separator: "/")).utf16.elementsEqual(path.utf16)
  }

  /// `path.dirname` of a resolved path: everything before its last slash, or `/`.
  static func dirname(_ path: String) -> String {
    let units = Array(path.utf16)
    guard let slash = units.lastIndex(of: 0x2F), slash > 0 else { return units.isEmpty ? "." : "/" }
    return JSText.string(units[..<slash])
  }

  /// node:path's `normalizeString`: the parts without empty ones and `.`, `..` taking the part before it away (kept
  /// when there is none and the path may go above its start).
  private static func segments(_ path: String, aboveRoot: Bool) -> [String] {
    var out: [String] = []
    for part in path.jsSplit("/") {
      switch part {
      case "", ".": continue
      case "..":
        if let last = out.last, last != ".." {
          out.removeLast()
        } else if aboveRoot {
          out.append("..")
        }
      default: out.append(part)
      }
    }
    return out
  }
}
