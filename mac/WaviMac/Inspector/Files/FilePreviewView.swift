// The read-only preview of one file in place of the tree (PRD F17; src/renderer/panels/files/FilePreview.tsx): a row
// with ← back, the path and the git letter, then the text in SF Mono with line numbers and change marks, long lines
// wrapped. Binary, over 1 MB, deleted and unreadable files say so. Esc or ← goes back to the tree; the file actions'
// keys (FileAction) work here too. Code in a known language is coloured as the Electron app colours it (WaviCore's
// CodeHighlighter, CodeColors' table): the text shows plain at once and the colours follow; over 200 000 characters it
// stays plain. A Markdown file opens rendered
// (MarkdownView), with its source one click away.
import SwiftUI
import WaviCore
import WaviKit

struct FilePreviewView: View {
  let store: FilesStore
  let root: String
  let path: String
  let letter: GitLetter?
  /// Bumped when the file may have changed on disk.
  let revision: Int
  /// A Markdown file shows its source (the header's toggle).
  let source: Bool
  /// The line a `path:line` link asked for: scrolled to the middle once per request and marked (Figma 143E).
  var line: Int? = nil
  var request = 0
  /// The session shown: 插入路径到终端 (⌘⇧I) types into it.
  var session: String? = nil

  /// What one load asks for: another file, letter or revision reads the file again.
  private struct Request: Hashable {
    var root: String
    var path: String
    var letter: GitLetter?
    var revision: Int
  }

  private struct Shown: Equatable {
    var path: String
    var preview: FilePreview
    var lines: [PreviewLine]
    var truncated: Bool
    /// A Markdown file's blocks, rendered unless the source is asked for.
    var blocks: [MarkdownBlock]?
    /// The text's lines as read (tabs not expanded): what a colouring must still match to be shown.
    var kept: [String]?
  }

  @State private var shown: Shown?
  @State private var failed: String?
  /// Bumped by every load; a step of an older load is dropped.
  @State private var generation = 0
  /// The request the preview last scrolled for.
  @State private var scrolledFor: Int?

  private struct ScrollTarget: Hashable {
    var request: Int
    var line: Int?
    var count: Int
  }
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      header
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    .focusable()
    .focused($focused)
    .focusEffectDisabled()
    .onKeyPress(phases: .down) { press in key(press) }
    .onAppear { focused = true }
    .task(id: Request(root: root, path: path, letter: letter, revision: revision)) { await load() }
  }

  private var header: some View {
    let dir = FileTreeModel.parent(path)
    let name = FileTreeModel.baseName(path)
    return HStack(spacing: 6) {
      Button(action: back) {
        Image(systemName: "chevron.left")
          .foregroundStyle(.secondary)
          .frame(minWidth: 16, minHeight: 24)
          .contentShape(.rect)
      }
      .buttonStyle(.stateIcon)
      .help(Text("返回目录树 · Esc"))
      .accessibilityLabel(Text("返回目录树"))
      Text(pathText(dir: dir, name: name))
        .font(.system(size: 11, design: .monospaced))
        .lineLimit(1)
        .truncationMode(.head)
        .help(Text(verbatim: path))
      if let line {
        Text("第 \(line) 行")
          .font(.system(size: 11))
          .foregroundStyle(.tertiary)
          .lineLimit(1)
          .layoutPriority(1)
      }
      if let letter {
        let mark = FileMark(letter)
        Text(verbatim: mark.rawValue)
          .font(.system(size: 11, design: .monospaced))
          .foregroundStyle(mark.color)
          .help(Text(mark.title))
          .accessibilityLabel(Text(mark.title))
      }
      Spacer(minLength: 0)
      if MarkdownModel.isMarkdownPath(path) {
        let title: LocalizedStringKey = source ? "显示渲染结果" : "显示源码"
        Button {
          store.setPreviewSource(root, !source)
        } label: {
          Image(systemName: source ? "book" : "doc.plaintext")
            .foregroundStyle(source ? .primary : .secondary)
            .frame(minWidth: 16, minHeight: 24)
            .contentShape(.rect)
        }
        .buttonStyle(.stateIcon)
        .help(Text(title))
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(source ? .isSelected : [])
      }
      Button {
        store.run(.open, root, (path, false))
      } label: {
        Image(systemName: "chevron.left.forwardslash.chevron.right")
          .foregroundStyle(.secondary)
          .frame(minWidth: 16, minHeight: 24)
          .contentShape(.rect)
      }
      .buttonStyle(.stateIcon)
      .help(Text("用默认编辑器打开 · ⌘↩"))
      .accessibilityLabel(Text("用默认编辑器打开"))
    }
    .frame(height: 24)
  }

  /// The folder in tertiary text, the file name in medium weight; long folders give way from the left.
  private func pathText(dir: String, name: String) -> AttributedString {
    var folder = AttributedString(dir.isEmpty ? "" : dir + "/")
    folder.foregroundColor = Color(nsColor: .tertiaryLabelColor)
    var file = AttributedString(name)
    file.font = .system(size: 11, weight: .medium, design: .monospaced)
    return folder + file
  }

  @ViewBuilder
  private var content: some View {
    let current = shown?.path == path ? shown : nil
    if let message = message(current) {
      Text(message)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
    } else if let current, !source, let blocks = current.blocks {
      MarkdownView(store: store, root: root, path: path, blocks: blocks)
        #if DEBUG
          .onAppear { FilesPanelCheck.drawnMarkdown = (path, blocks) }
          .onDisappear { FilesPanelCheck.drawnMarkdown = ("", []) }
        #endif
    } else if let current {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(current.lines) { PreviewLineView(line: $0, target: $0.number == line).id($0.number) }
            if current.truncated {
              Text("只显示前 \(PreviewModel.maxLines) 行，用默认编辑器打开查看全部（⌘↩）")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.top, 8)
                .padding(.leading, 2 + 34 + 16)
            }
          }
          .padding(.bottom, 8)
        }
        .task(id: ScrollTarget(request: request, line: line, count: current.lines.count)) {
          // FilePreview.tsx: centre the asked line once the text is in, once per request.
          guard let line, current.lines.contains(where: { $0.number == line }), scrolledFor != request else { return }
          scrolledFor = request
          proxy.scrollTo(line, anchor: .center)
        }
      }
      .accessibilityLabel(Text("\(path) 预览"))
    }
  }

  private func message(_ current: Shown?) -> LocalizedStringKey? {
    if failed != nil { return "无法读取这个文件" }
    switch current?.preview {
    case .binary: return "二进制文件，无法预览"
    case .tooLarge: return "文件超过 1 MB，用默认编辑器打开（⌘↩）"
    case .missing: return "文件已删除"
    case .text, nil: return nil
    }
  }

  /// FilePreview.tsx's load, in two steps: the text shows plain at once, then the coloured lines replace it when the
  /// highlighter returns, unless another load (another file, or the file changed) started meanwhile.
  private func load() async {
    let request = (root, path, letter)
    generation += 1
    let current = generation
    do {
      let loaded = try await store.source.read(request.0, request.1, marks: letter == .modified || letter == .added)
      guard !Task.isCancelled, generation == current else { return }
      let plain = await Task.detached { () -> Shown in
        guard case .text(let text) = loaded.preview else {
          return Shown(path: loaded.path, preview: loaded.preview, lines: [], truncated: false)
        }
        let split = PreviewModel.split(text)
        let rows = PreviewModel.rows(
          split.kept, marks: loaded.marks, allAdded: request.2 == .untracked, colored: nil)
        let blocks = MarkdownModel.isMarkdownPath(loaded.path) ? MarkdownBlocks.parse(text) : nil
        return Shown(
          path: loaded.path, preview: loaded.preview, lines: rows, truncated: split.truncated, blocks: blocks,
          kept: split.kept)
      }.value
      guard !Task.isCancelled, generation == current else { return }
      shown = plain
      failed = nil
      record(colored: false)

      guard let kept = plain.kept else { return }
      let colored = await Task.detached { () -> [PreviewLine]? in
        let highlighter = CodeHighlighter.shared
        guard let language = await highlighter.language(ofPath: loaded.path),
          let tokens = await highlighter.lines(
            kept.joined(separator: "\n"), language: language, max: Highlight.maxPreviewChars)
        else { return nil }
        return PreviewModel.rows(kept, marks: loaded.marks, allAdded: request.2 == .untracked, colored: tokens)
      }.value
      // Another file, or the same file read again, since: this colouring belongs to text no longer shown.
      guard let colored, !Task.isCancelled, generation == current, shown?.path == loaded.path, shown?.kept == kept
      else { return }
      shown?.lines = colored
      record(colored: true)
    } catch {
      guard !Task.isCancelled, generation == current else { return }
      failed = String(describing: error)
      record(colored: false)
    }
  }

  private func record(colored: Bool) {
    #if DEBUG
      let current = shown?.path == path ? shown : nil
      FilesPanelCheck.drawnPreview = (path, current?.lines ?? [], failed != nil ? "error" : current?.preview.kind ?? "")
      FilesPanelCheck.previewSteps.append((path, colored, current?.lines ?? []))
    #endif
  }

  private func back() {
    store.reveal(root, path)
    store.returning = true
    store.showPreview(root, nil)
  }

  private func key(_ press: KeyPress) -> KeyPress.Result {
    if press.key == .escape || (press.key == .leftArrow && press.modifiers.isDisjoint(with: [.command, .option])) {
      back()
      return .handled
    }
    guard let action = FileAction.forKey(press.key, characters: press.characters, press.modifiers),
      action != .preview
    else { return .ignored }
    store.run(action, root, (path, false), session: session)
    return .handled
  }
}

/// One line (Electron's 151:7399): a 2 wide change mark over the whole wrapped line, the number 34 wide right-aligned,
/// 16 between, the text in SF Mono 12 on a 20 high line.
private struct PreviewLineView: View {
  let line: PreviewLine
  /// The line a `path:line` link asked for, on the selected background.
  var target = false

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(verbatim: String(line.number))
        .foregroundStyle(.tertiary)
        .frame(width: 34, alignment: .trailing)
        .padding(.leading, 2)
      // The text's colour is the primary label colour; a coloured run's own colour wins over it.
      Group {
        if let colored = line.colored { Text(colored) } else { Text(verbatim: line.text) }
      }
      .lineSpacing(5)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.leading, 16)
      .padding(.trailing, 12)
      .textSelection(.enabled)
    }
    .font(.system(size: 12, design: .monospaced))
    .frame(minHeight: 20)
    .background {
      if target { Rectangle().fill(.quinary) }
    }
    .background(alignment: .leading) {
      if let mark = line.mark {
        Rectangle()
          .fill(mark == .add ? Color.green : Color.orange)
          .frame(width: 2)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityValue(line.mark.map { Text($0 == .add ? "新增的行" : "改动的行") } ?? Text(verbatim: ""))
  }
}
