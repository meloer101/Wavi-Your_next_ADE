// The 文件 view's pure logic: the tree's rows (src/renderer/panels/files/tree-model.ts `treeRows`, `stepRow`), the
// preview's lines (preview-model.ts `previewLines`) and the keys of the file actions (keys.ts `fileActionForKey`).
import SwiftUI
import WaviKit

/// One row of the tree (Figma 138I).
struct FileTreeRow: Hashable, Identifiable {
  /// Relative to the worktree root.
  var path: String
  var name: String
  var depth: Int
  var dir: Bool
  var expanded: Bool
  /// Expanded but its listing has not arrived yet.
  var loading: Bool
  /// The git letter, or "•" on a folder that contains changes.
  var mark: FileMark?
  var ignored: Bool

  var id: String { path }
}

/// A row's git mark: a letter of `git status`, or a folder that contains changes. Drawn as its letter in its colour, and
/// named in words for VoiceOver and the tooltip, so the status is not colour alone.
enum FileMark: String, Hashable {
  case modified = "M"
  case added = "A"
  case deleted = "D"
  case untracked = "U"
  case contains = "•"

  init(_ letter: GitLetter) {
    switch letter {
    case .modified: self = .modified
    case .added: self = .added
    case .deleted: self = .deleted
    case .untracked: self = .untracked
    }
  }

  /// FilesView.module.css `.mark`: M and "•" attention, A and U the diff's added colour, D its deleted colour.
  var color: Color {
    switch self {
    case .modified, .contains: .orange
    case .added, .untracked: .green
    case .deleted: .red
    }
  }

  var title: LocalizedStringKey {
    switch self {
    case .modified: "已修改"
    case .added: "新增"
    case .deleted: "已删除"
    case .untracked: "未跟踪"
    case .contains: "包含改动"
    }
  }
}

enum FileTreeModel {
  static func join(_ dir: String, _ name: String) -> String { dir.isEmpty ? name : "\(dir)/\(name)" }

  static func parent(_ path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return "" }
    return String(path[..<slash])
  }

  static func baseName(_ path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return path }
    return String(path[path.index(after: slash)...])
  }

  static func mark(_ path: String, dir: Bool, _ status: StatusIndex) -> FileMark? {
    if let letter = status.letter(path) { return FileMark(letter) }
    return dir && status.hasChanges(path) ? .contains : nil
  }

  /// The lazily loaded tree, depth first, showing only what is expanded.
  static func rows(children: [String: [DirEntry]], expanded: Set<String>, status: StatusIndex) -> [FileTreeRow] {
    var rows: [FileTreeRow] = []
    func walk(_ dir: String, _ depth: Int) {
      for entry in children[dir] ?? [] {
        let path = join(dir, entry.name)
        let open = entry.dir && expanded.contains(path)
        rows.append(
          FileTreeRow(
            path: path, name: entry.name, depth: depth, dir: entry.dir, expanded: open,
            loading: open && children[path] == nil, mark: mark(path, dir: entry.dir, status),
            ignored: status.ignored(path)))
        if open { walk(path, depth + 1) }
      }
    }
    walk("", 0)
    return rows
  }

  enum Step { case up, down, left, right }

  /// Row to move to from `index` with ↑ / ↓ / ← / → (nil = stay). `→` on a closed folder and `←` on an open one are
  /// the caller's (they open / close it).
  static func step(_ rows: [FileTreeRow], _ index: Int?, _ key: Step) -> Int? {
    if rows.isEmpty { return nil }
    guard let index else { return 0 }
    guard rows.indices.contains(index) else { return nil }
    let row = rows[index]
    switch key {
    case .up: return index > 0 ? index - 1 : nil
    case .down: return index < rows.count - 1 ? index + 1 : nil
    case .right:
      return row.dir && row.expanded && index + 1 < rows.count && rows[index + 1].depth == row.depth + 1
        ? index + 1 : nil
    case .left:
      return (0..<index).reversed().first { rows[$0].depth < row.depth }
    }
  }
}

/// What a key asks of the tree or the preview (keys.ts FILE_SHORTCUTS; 插入路径到终端 comes with the terminal's input).
enum FileAction {
  case preview
  case open
  case reveal
  case copy

  /// The action of a key press, if any: ⏎ preview, ⌘⏎ open in the default editor, ⌘⇧R show in Finder, ⌥⌘C copy the
  /// relative path.
  static func forKey(_ key: KeyEquivalent, characters: String, _ modifiers: EventModifiers) -> FileAction? {
    if modifiers.contains(.control) { return nil }
    let shift = modifiers.contains(.shift)
    let option = modifiers.contains(.option)
    let command = modifiers.contains(.command)
    if key == .return {
      if shift || option { return nil }
      return command ? .open : .preview
    }
    guard command else { return nil }
    let letter = characters.lowercased()
    if shift && !option && letter == "r" { return .reveal }
    if option && !shift && (letter == "c" || letter == "ç") { return .copy }
    return nil
  }
}

/// One line of the preview (Figma 13F in the Electron app): number, text and change mark.
struct PreviewLine: Hashable, Identifiable {
  var number: Int
  var text: String
  var mark: LineMark?

  var id: Int { number }
}

enum PreviewModel {
  /// Longer files show this many lines; the rest is one ⌘⏎ away in the default editor.
  static let maxLines = 10_000

  /// `marks` = the file's changed ranges; `allAdded` for a file git does not track yet.
  static func lines(_ text: String, marks: [LineMarkRange], allAdded: Bool) -> (rows: [PreviewLine], truncated: Bool) {
    var all = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
      .components(separatedBy: "\n")
    // A final newline ends the last line; it does not start an empty one.
    if all.count > 1 && all.last == "" { all.removeLast() }
    let truncated = all.count > maxLines
    let kept = truncated ? Array(all.prefix(maxLines)) : all
    let rows = kept.enumerated().map { offset, line -> PreviewLine in
      let number = offset + 1
      let mark: LineMark? =
        allAdded ? .add : marks.first { number >= $0.from && number <= $0.to }?.kind
      return PreviewLine(number: number, text: line.replacingOccurrences(of: "\t", with: "  "), mark: mark)
    }
    return (rows, truncated)
  }
}
