// The tree (Figma 138I; src/renderer/panels/files/FileTree.tsx): rows 24 high, 16 per level, the chevron, the folder or
// document symbol, the name and the git letter. A click selects (a folder opens on the first click), a double-click
// previews a file; ↑↓ move, → opens or steps in, ← closes or steps out, ⏎ opens a folder or previews a file, and the
// file actions' keys (FileAction) work on the selected row. The right-click menu holds the same actions.
import SwiftUI
import WaviKit

struct FileTreeView: View {
  let store: FilesStore
  let root: String
  let files: RootFiles

  @FocusState private var focused: Bool

  private var rows: [FileTreeRow] {
    FileTreeModel.rows(
      children: files.children, expanded: files.expanded, status: WorktreeFiles.indexStatus(files.status))
  }

  var body: some View {
    let rows = rows
    let index = files.selected.flatMap { path in rows.firstIndex { $0.path == path } }
    Group {
      if files.errors[""] != nil {
        empty("无法读取这个文件夹")
      } else if files.children[""]?.isEmpty == true {
        empty("文件夹是空的")
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 0) {
              ForEach(rows) { row in
                FileTreeRowView(row: row, selected: row.path == files.selected, focused: focused)
                  .id(row.path)
                  .contentShape(.rect)
                  .onTapGesture { click(row) }
                  .contextMenu { menu(row) }
              }
            }
          }
          .onChange(of: files.selected) { _, path in
            if let path { proxy.scrollTo(path) }
          }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { press in key(press, rows, index) }
        .onAppear {
          if store.returning {
            store.returning = false
            focused = true
          }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("文件"))
      }
    }
    #if DEBUG
      .onChange(of: rows, initial: true) { _, rows in FilesPanelCheck.drawnRows = rows }
    #endif
  }

  private func empty(_ text: LocalizedStringKey) -> some View {
    Text(text)
      .foregroundStyle(.secondary)
      .padding(.horizontal, 8)
      .padding(.vertical, 4)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func click(_ row: FileTreeRow) {
    focused = true
    let count = NSApp.currentEvent?.clickCount ?? 1
    store.select(root, row.path)
    if row.dir {
      // A folder opens on the first click; the second click of a double-click must not shut it again.
      if count == 1 { store.toggle(root, row.path) }
    } else if count == 2 {
      store.showPreview(root, row.path)
    }
  }

  private func activate(_ row: FileTreeRow) {
    if row.dir { store.toggle(root, row.path) } else { store.showPreview(root, row.path) }
  }

  private func key(_ press: KeyPress, _ rows: [FileTreeRow], _ index: Int?) -> KeyPress.Result {
    let row = index.map { rows[$0] }
    func move(_ to: Int?) -> KeyPress.Result {
      if let to, rows.indices.contains(to) { store.select(root, rows[to].path) }
      return .handled
    }
    let plain = press.modifiers.isDisjoint(with: [.command, .option, .control])
    switch press.key {
    case .downArrow where plain: return move(FileTreeModel.step(rows, index, .down))
    case .upArrow where plain: return move(FileTreeModel.step(rows, index, .up))
    case .rightArrow where plain:
      guard let row else { return .ignored }
      if row.dir && !row.expanded {
        store.toggle(root, row.path)
        return .handled
      }
      return move(FileTreeModel.step(rows, index, .right))
    case .leftArrow where plain:
      guard let row else { return .ignored }
      if row.dir && row.expanded {
        store.toggle(root, row.path)
        return .handled
      }
      return move(FileTreeModel.step(rows, index, .left))
    default:
      guard let row, let action = FileAction.forKey(press.key, characters: press.characters, press.modifiers) else {
        return .ignored
      }
      if action == .preview { activate(row) } else { store.run(action, root, (row.path, row.dir)) }
      return .handled
    }
  }

  @ViewBuilder
  private func menu(_ row: FileTreeRow) -> some View {
    let target = (path: row.path, dir: row.dir)
    Button("预览", systemImage: "document") { store.run(.preview, root, target) }
      .keyboardShortcut(.return, modifiers: [])
      .disabled(row.dir)
    Button("用默认编辑器打开", systemImage: "chevron.left.forwardslash.chevron.right") {
      store.run(.open, root, target)
    }
    .keyboardShortcut(.return, modifiers: .command)
    Button("在 Finder 中显示", systemImage: "folder") { store.run(.reveal, root, target) }
      .keyboardShortcut("r", modifiers: [.command, .shift])
    Button("复制相对路径", systemImage: "doc.on.doc") { store.run(.copy, root, target) }
      .keyboardShortcut("c", modifiers: [.command, .option])
  }
}

/// One FileTreeRow (Figma 138I): 8 + 16 per level in, 6 between the parts, 4 above and below, radius 8 when selected.
private struct FileTreeRowView: View {
  let row: FileTreeRow
  let selected: Bool
  let focused: Bool

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: row.expanded ? "chevron.down" : "chevron.right")
        .font(.system(size: 9, weight: .semibold))
        .foregroundStyle(.secondary)
        .frame(width: 10)
        .opacity(row.dir ? 1 : 0)
      Image(systemName: row.dir ? "folder" : "document")
        .foregroundStyle(
          row.ignored ? AnyShapeStyle(.tertiary) : row.dir ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
      Text(verbatim: row.name)
        .foregroundStyle(row.ignored ? .tertiary : .primary)
        .lineLimit(1)
        .truncationMode(.middle)
      Spacer(minLength: 0)
      if let mark = row.mark {
        Text(verbatim: mark.rawValue)
          .font(.system(size: 11, design: .monospaced))
          .foregroundStyle(mark.color)
          .help(Text(mark.title))
          .accessibilityLabel(Text(mark.title))
      }
    }
    .font(.body)
    .padding(.leading, 8 + CGFloat(row.depth) * 16)
    .padding(.trailing, 8)
    .frame(height: 24)
    .background {
      if selected {
        RoundedRectangle(cornerRadius: 8).fill(focused ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.quinary))
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
