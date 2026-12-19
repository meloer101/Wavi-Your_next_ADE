// The tree (Figma 138I; src/renderer/panels/files/FileTree.tsx): rows 24 high, 16 per level, the chevron, the folder or
// document symbol, the name and the git letter. A click selects (a folder opens on the first click), a double-click
// previews a file (an `.html` file opens in the built-in browser); ↑↓ move, → opens or steps in, ← closes or steps
// out, ⏎ opens a folder or previews a file, and the file actions' keys (FileAction) work on the selected row. The
// right-click menu holds the same actions (Figma 143B, 插入路径到终端 included). A row drags out as its file. Above the
// tree, FilesView.tsx's filter row: the name filter (Esc clears it, ↓ moves to the tree) and 有改动 N, which shows only
// the changed files; both draw the matches as a tree with every folder open (FileTreeModel.pathRows).
import SwiftUI
import WaviKit

struct FileTreeView: View {
  let store: FilesStore
  let root: String
  let files: RootFiles
  /// The session shown: 插入路径到终端 types into it.
  let session: String

  private enum Focus { case filter, tree }
  @FocusState private var focus: Focus?
  private var focused: Bool { focus == .tree }

  var body: some View {
    let status = WorktreeFiles.indexStatus(files.status)
    let rows = FileTreeModel.rows(files, status: status)
    let index = files.selected.flatMap { path in rows.firstIndex { $0.path == path } }
    VStack(alignment: .leading, spacing: 6) {
      filterField(count: status.count)
      if rows.isEmpty, let message = emptyMessage {
        Text(message)
          .foregroundStyle(.secondary)
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
          .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 0) {
              ForEach(rows) { row in
                FileTreeRowView(row: row, selected: row.path == files.selected, focused: focused)
                  .id(row.path)
                  .contentShape(.rect)
                  .onTapGesture { click(row) }
                  .onDrag { store.dragItem(root, row.path) }
                  .contextMenu { menu(row) }
              }
            }
          }
          .onChange(of: files.selected) { _, path in
            if let path { proxy.scrollTo(path) }
          }
        }
        .focusable()
        .focused($focus, equals: .tree)
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { press in key(press, rows, index) }
        .onChange(of: focus) { _, now in
          // FileTree.tsx onFocus: the keyboard's row is the first one when none is selected.
          if now == .tree && store.files(root).selected == nil, let first = rows.first {
            store.select(root, first.path)
          }
        }
        .onAppear {
          if store.returning {
            store.returning = false
            focus = .tree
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

  /// FilesView.tsx `empty`: what an empty tree says, by mode.
  private var emptyMessage: LocalizedStringKey? {
    let query = files.filter.trimmingCharacters(in: .whitespacesAndNewlines)
    if files.errors[""] != nil { return "无法读取这个文件夹" }
    if files.changedOnly {
      if files.status == nil { return "不是 git 仓库" }
      return query.isEmpty ? "没有改动" : "没有匹配的改动"
    }
    if !query.isEmpty { return files.allFiles == nil ? "正在查找…" : "没有匹配的文件" }
    return files.children[""]?.isEmpty == true ? "文件夹是空的" : nil
  }

  /// FilesView.tsx's filter row: the name filter and 有改动 N (only the changed files). Esc clears the filter, ↓ hands
  /// the keyboard to the tree.
  private func filterField(count: Int) -> some View {
    let filter = Binding(get: { files.filter }, set: { store.setFilter(root, $0) })
    let unavailable = files.status == nil && !files.changedOnly
    return HStack(spacing: 6) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      TextField("筛选文件名", text: filter)
        .textFieldStyle(.plain)
        .autocorrectionDisabled()
        .focused($focus, equals: .filter)
        .onKeyPress(.escape) {
          guard !files.filter.isEmpty else { return .ignored }
          store.setFilter(root, "")
          return .handled
        }
        .onKeyPress(.downArrow) {
          focus = .tree
          return .handled
        }
      Button {
        store.setChangedOnly(root, !files.changedOnly)
      } label: {
        Text("有改动 \(count)")
          .font(.caption)
          .foregroundStyle(files.changedOnly ? .primary : unavailable ? .tertiary : .secondary)
          .padding(.horizontal, 8)
          .frame(height: 20)
          .background {
            if files.changedOnly { RoundedRectangle(cornerRadius: 5).fill(.quaternary) }
          }
          .contentShape(.rect)
      }
      .buttonStyle(StateButtonStyle(shape: .rounded(5)))
      .disabled(unavailable)
      .help(Text(files.changedOnly ? "显示全部文件" : "只显示有改动的文件"))
      .accessibilityAddTraits(files.changedOnly ? .isSelected : [])
    }
    .padding(.leading, 8)
    .padding(.trailing, 4)
    .frame(height: 28)
    .background(RoundedRectangle(cornerRadius: 8).fill(.quinary))
  }

  private func click(_ row: FileTreeRow) {
    focus = .tree
    let count = NSApp.currentEvent?.clickCount ?? 1
    store.select(root, row.path)
    if row.dir {
      // A folder opens on the first click; the second click of a double-click must not shut it again.
      if count == 1 { store.toggle(root, row.path) }
    } else if count == 2 {
      store.activate(root, row.path)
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
      if action == .preview {
        activate(row)
      } else {
        store.run(action, root, (row.path, row.dir), session: session)
      }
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
    Divider()
    Button("插入路径到终端", systemImage: "at") { store.run(.insert, root, target, session: session) }
      .keyboardShortcut("i", modifiers: [.command, .shift])
    Button("复制相对路径", systemImage: "doc.on.doc") { store.run(.copy, root, target) }
      .keyboardShortcut("c", modifiers: [.command, .option])
  }
}

/// One FileTreeRow (Figma 138I): 8 + 16 per level in, 6 between the parts, 4 above and below, radius 8 when selected.
private struct FileTreeRowView: View {
  static let fill = NSColor.dynamic(light: .black.withAlphaComponent(0.03), dark: .white.withAlphaComponent(0.03))
  static let focusedFill = NSColor.dynamic(
    light: .black.withAlphaComponent(0.05), dark: .white.withAlphaComponent(0.05))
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
      // A faint fill (138I: #181818 on the panel's #131313, #F3F3F3 on #F8F8F8); the system fills came out at
      // #2D / #F0, louder than the frame, and `.primary` is re-mapped by the glass to almost nothing. Fixed
      // components, a shade more while the tree has the keyboard.
      if selected {
        RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: focused ? Self.focusedFill : Self.fill))
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
