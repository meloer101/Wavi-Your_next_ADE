// The overview's 笔记 page (PRD v1.371 ③, Figma 167E light `2728:60737` / dark `2728:62211`): on the left 「新建一页」
// and the pages grouped by project (sidebar order), last changed first, each with its age; on the right the open page:
// 项目 · when it was edited, then its markdown as plain text — the first line set as the title, `#` lines as headings,
// the marks left in the text (no rendering). A selection gets 「转成任务」 floating above it: a 待办 card in the
// page's project, the selection kept. A page's menu has 删除, with 撤销 in a bar. Text is saved as it is typed
// (NotebookModel).
import AppKit
import SwiftUI
import WaviCore
import WaviKit

struct NotebookPage: View {
  @Bindable var model: NotebookModel
  let filter: String
  @State private var hovered: String?

  /// 167E: the list 240 wide, 16 from the sidebar and from the line; the text 56 after the line, at most 680 wide.
  static let listWidth: CGFloat = 240
  static let textWidth: CGFloat = 680

  var body: some View {
    let groups = NoteText.groups(shownPages, projects: model.projects.map(\.id))
    HStack(spacing: 0) {
      pageList(groups)
        .frame(width: Self.listWidth)
        .padding(.horizontal, 16)
      Rectangle()
        .fill(Color(nsColor: .separatorColor))
        .frame(width: 1)
        .padding(.vertical, 8)
      editor
        .padding(.leading, 56)
        .padding(.trailing, 24)
        .frame(maxWidth: Self.textWidth + 80, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .background(Color(nsColor: .sessionColumn))
    .overlay(alignment: .bottom) {
      if let text = model.undoText {
        HStack(spacing: 8) {
          Text(verbatim: text)
          Button("撤销") { model.undo() }
            .buttonStyle(.link)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(.bar, in: .rect(cornerRadius: 10))
        .padding(.bottom, 16)
        .accessibilityElement(children: .combine)
      }
    }
    .onAppear {
      model.open(userData: AppProfile.dir)
      // The latest page of a listed project once the pages are read (the body above may predate the read).
      guard model.selected == nil, model.openRequest == nil else { return }
      let listed = NoteText.groups(model.pages, projects: model.projects.map(\.id)).first?.pages.first
      model.select((listed ?? model.pages.first)?.id)
    }
    .onDisappear { model.flush() }
    // The menu bar panel's row: that page, open.
    .onChange(of: model.openRequest, initial: true) { _, id in
      guard let id else { return }
      model.openRequest = nil
      model.open(userData: AppProfile.dir)
      model.select(id)
    }
  }

  /// The pages the filter keeps: its words in the title or the text, any case.
  private var shownPages: [NotePage] {
    let words = filter.split(whereSeparator: \.isWhitespace)
    guard !words.isEmpty else { return model.pages }
    return model.pages.filter { page in words.allSatisfy { page.text.localizedCaseInsensitiveContains($0) } }
  }

  // MARK: - The page list

  private func pageList(_ groups: [(projectId: String, pages: [NotePage])]) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 2) {
        newPageRow
        ForEach(groups, id: \.projectId) { group in
          Text(verbatim: model.projectName(group.projectId))
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.secondary)
            .padding(.leading, 8)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
          ForEach(group.pages) { page in pageRow(page) }
        }
        if let problem = model.problem {
          Text(verbatim: problem)
            .font(.system(size: 12))
            .foregroundStyle(Color(nsColor: .systemRed))
            .padding(.horizontal, 8)
            .padding(.top, 8)
        }
      }
      .padding(.top, 8)
      .padding(.bottom, 24)
    }
    .scrollIndicators(.automatic)
  }

  /// 「新建一页」: a page in the open page's project; held, the projects to pick another.
  private var newPageRow: some View {
    Menu {
      ForEach(model.projects, id: \.id) { project in
        Button {
          model.newPage(project: project.id)
        } label: {
          Text(verbatim: project.name)
        }
      }
    } label: {
      HStack(spacing: 8) {
        Image(systemName: "square.and.pencil").font(.system(size: 13))
        Text("新建一页").font(.system(size: 13))
      }
      .foregroundStyle(.secondary)
      .padding(.leading, 8)
      .padding(.vertical, 6)
      .contentShape(.rect)
    } primaryAction: {
      model.newPage(project: model.newPageProject)
    }
    .menuStyle(.button)
    .buttonStyle(.stateChip)
    .menuIndicator(.hidden)
    .fixedSize()
    .disabled(model.projects.isEmpty)
  }

  private func pageRow(_ page: NotePage) -> some View {
    let selected = page.id == model.selected
    return HStack(spacing: 8) {
      Image(systemName: "text.document")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
      Text(verbatim: NotebookModel.shownTitle(page))
        .font(.system(size: 13, weight: selected ? .medium : .regular))
        .foregroundStyle(page.title.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
        .lineLimit(1)
      Spacer(minLength: 8)
      Text(verbatim: model.ageText(page))
        .font(.system(size: 12))
        .foregroundStyle(.tertiary)
        .fixedSize()
    }
    .padding(.horizontal, 8)
    .frame(height: 30)
    .background {
      if selected || hovered == page.id {
        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(TaskListStyle.fill)
      }
    }
    .contentShape(.rect(cornerRadius: 6))
    .onHover { inside in
      if inside { hovered = page.id } else if hovered == page.id { hovered = nil }
    }
    .onTapGesture { model.select(page.id) }
    .contextMenu {
      Button("删除", role: .destructive) { model.remove(page.id) }
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
  }

  // MARK: - The editor

  @ViewBuilder private var editor: some View {
    if let page = model.page(model.selected) {
      VStack(alignment: .leading, spacing: 10) {
        Text(verbatim: "\(model.projectName(page.projectId)) · " + String(ui: "\(model.ageText(page))编辑"))
          .font(.system(size: 12))
          .foregroundStyle(.tertiary)
        NoteEditor(
          text: model.text, pageId: page.id, focusCount: model.focusCount, edit: { model.edit($0, page: $1) },
          selection: { model.selection = $0 }
        )
        .overlay(alignment: .topLeading) { toTask }
      }
      .padding(.top, 20)
    }
  }

  /// 「转成任务」 over the selection's first line (below it when that line is at the top), then the answer in its place.
  @ViewBuilder private var toTask: some View {
    if let selection = model.selection {
      let height: CGFloat = 24
      let above = selection.rect.minY - height - 6
      let y = above >= 0 ? above : selection.rect.maxY + 6
      Group {
        if let converted = model.converted {
          Text(verbatim: converted)
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10)
            .frame(height: height)
            .background(TaskListStyle.fill, in: .capsule)
            .background(.bar, in: .capsule)
        } else {
          Button {
            let text = selection.text
            Task { await model.makeTask(from: text) }
          } label: {
            HStack(spacing: 5) {
              Image(systemName: "checklist").font(.system(size: 11, weight: .medium))
              Text("转成任务").font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(height: height)
            .background(Color.accentColor, in: .capsule)
            .contentShape(.capsule)
          }
          .buttonStyle(StateButtonStyle(onFill: true))
          .accessibilityIdentifier(NoteEditor.toTaskId)
        }
      }
      .fixedSize()
      .offset(x: max(0, selection.rect.minX), y: y)
    }
  }
}

/// The selected text and where its first line is, in the editor's points from its top left.
struct NoteSelection: Equatable {
  let text: String
  let rect: CGRect
}

/// The page's text: an NSTextView over plain text (the task field's composer view sends on ⏎, an editor does not),
/// styled by line (NoteStyle) and reporting its selection.
struct NoteEditor: NSViewRepresentable {
  let text: String
  let pageId: String
  let focusCount: Int
  /// The text typed, and the page the view showed while it was typed.
  let edit: (String, String) -> Void
  let selection: (NoteSelection?) -> Void

  static let identifier = "notebook.editor"
  static let toTaskId = "notebook.toTask"

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.borderType = .noBorder
    let view = NSTextView()
    view.identifier = NSUserInterfaceItemIdentifier(Self.identifier)
    view.delegate = context.coordinator
    view.textStorage?.delegate = context.coordinator
    view.isRichText = false
    view.importsGraphics = false
    view.allowsUndo = true
    view.usesFindBar = true
    view.isIncrementalSearchingEnabled = true
    view.drawsBackground = false
    view.textColor = .labelColor
    view.textContainerInset = NSSize(width: 0, height: 0)
    view.textContainer?.lineFragmentPadding = 0
    view.textContainer?.widthTracksTextView = true
    view.isVerticallyResizable = true
    view.isHorizontallyResizable = false
    view.autoresizingMask = [.width]
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.isAutomaticTextReplacementEnabled = false
    view.typingAttributes = NoteStyle.body
    view.string = text
    NoteStyle.restyleAll(view.textStorage)
    scroll.documentView = view
    scroll.contentView.postsBoundsChangedNotifications = true
    context.coordinator.observe(scroll)
    context.coordinator.pageId = pageId
    context.coordinator.focusCount = focusCount
    if focusCount > 0 { context.coordinator.focus(view) }
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let view = scroll.documentView as? NSTextView else { return }
    let coordinator = context.coordinator
    coordinator.parent = self
    let switched = coordinator.pageId != pageId
    if view.string != text, !view.hasMarkedText() {
      let kept = view.selectedRange()
      view.string = text
      NoteStyle.restyleAll(view.textStorage)
      // Text added at the end (the panel's ⏎) keeps the caret; another page starts at the top.
      if !switched, NSMaxRange(kept) <= (text as NSString).length { view.setSelectedRange(kept) }
    }
    if switched {
      coordinator.pageId = pageId
      view.setSelectedRange(NSRange(location: 0, length: 0))
      view.scroll(.zero)
      view.undoManager?.removeAllActions(withTarget: view.textStorage as Any)
      coordinator.report(view)
    }
    if coordinator.focusCount != focusCount {
      coordinator.focusCount = focusCount
      coordinator.focus(view)
    }
  }

  @MainActor
  final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
    var parent: NoteEditor
    var pageId = ""
    var focusCount = 0
    private var observer: (any NSObjectProtocol)?
    private var last: NoteSelection?

    init(_ parent: NoteEditor) { self.parent = parent }

    func observe(_ scroll: NSScrollView) {
      observer = NotificationCenter.default.addObserver(
        forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
      ) { [weak self, weak scroll] _ in
        MainActor.assumeIsolated {
          guard let view = scroll?.documentView as? NSTextView else { return }
          self?.report(view)
        }
      }
    }

    func focus(_ view: NSTextView) {
      DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
    }

    func textDidChange(_ notification: Notification) {
      guard let view = notification.object as? NSTextView else { return }
      parent.edit(view.string, pageId)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
      guard let view = notification.object as? NSTextView else { return }
      report(view)
    }

    nonisolated func textStorage(
      _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange,
      changeInLength delta: Int
    ) {
      guard editedMask.contains(.editedCharacters) else { return }
      // The text view's storage, edited on the main thread.
      nonisolated(unsafe) let storage = textStorage
      MainActor.assumeIsolated { NoteStyle.restyle(storage, around: editedRange) }
    }

    /// The selection's text and its first line's place, told after this update (never during one).
    func report(_ view: NSTextView) {
      let next = Self.selection(view)
      guard next != last else { return }
      last = next
      let parent = parent
      DispatchQueue.main.async { parent.selection(next) }
    }

    private static func selection(_ view: NSTextView) -> NoteSelection? {
      let range = view.selectedRange()
      guard range.length > 0, let scroll = view.enclosingScrollView, let layout = view.layoutManager,
        let container = view.textContainer
      else { return nil }
      let text = (view.string as NSString).substring(with: range)
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
      let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
      var first: CGRect?
      layout.enumerateEnclosingRects(
        forGlyphRange: glyphs, withinSelectedGlyphRange: glyphs, in: container
      ) { rect, stop in
        first = rect
        stop.pointee = true
      }
      guard var rect = first else { return nil }
      rect.origin.x += view.textContainerOrigin.x
      rect.origin.y += view.textContainerOrigin.y
      let inScroll = scroll.convert(rect, from: view)
      let top = scroll.isFlipped ? inScroll.minY : scroll.bounds.height - inScroll.maxY
      let shown = CGRect(x: inScroll.minX, y: top, width: inScroll.width, height: inScroll.height)
      // Scrolled out of sight: no button.
      guard shown.maxY > 0, shown.minY < scroll.bounds.height else { return nil }
      return NoteSelection(text: text, rect: shown)
    }
  }
}

/// How the page's lines look (Figma 167E): the first line the title (bold 22 on 34), a line that starts with `#` marks
/// and a space a heading (semibold 16 on 25), the rest body (14 on 22); 10 between lines. The marks stay in the text.
@MainActor
enum NoteStyle {
  static let body = attributes(size: 14, weight: .regular, line: 22)
  static let title = attributes(size: 22, weight: .bold, line: 34)
  static let heading = attributes(size: 16, weight: .semibold, line: 25)

  private static func attributes(size: CGFloat, weight: NSFont.Weight, line: CGFloat) -> [NSAttributedString.Key: Any] {
    let font = NSFont.systemFont(ofSize: size, weight: weight)
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = line
    paragraph.maximumLineHeight = line
    paragraph.paragraphSpacing = 10
    return [
      .font: font, .paragraphStyle: paragraph, .foregroundColor: NSColor.labelColor,
      .baselineOffset: (line - font.ascender + font.descender) / 4,
    ]
  }

  /// The lines an edit touched, the one after them (a line pushed down off the title) and the first line.
  static func restyle(_ storage: NSTextStorage?, around edited: NSRange) {
    guard let storage else { return }
    let string = storage.string as NSString
    let end = min(NSMaxRange(edited) + 1, string.length)
    let start = min(edited.location, string.length)
    // Inside the storage's own processing: no editing group of its own.
    restyle(storage, in: string.paragraphRange(for: NSRange(location: start, length: end - start)), grouped: false)
    restyle(storage, in: string.paragraphRange(for: NSRange(location: 0, length: 0)), grouped: false)
  }

  static func restyleAll(_ storage: NSTextStorage?) {
    guard let storage else { return }
    restyle(storage, in: NSRange(location: 0, length: (storage.string as NSString).length), grouped: true)
  }

  private static func restyle(_ storage: NSTextStorage, in range: NSRange, grouped: Bool) {
    let string = storage.string as NSString
    guard string.length > 0, range.length > 0 else { return }
    if grouped { storage.beginEditing() }
    string.enumerateSubstrings(in: range, options: [.byParagraphs, .substringNotRequired]) { _, _, line, _ in
      let style: [NSAttributedString.Key: Any]
      if line.location == 0 {
        style = title
      } else if isHeading(string, at: line.location) {
        style = heading
      } else {
        style = body
      }
      storage.setAttributes(style, range: line)
    }
    if grouped { storage.endEditing() }
  }

  /// `#`… then a space or a tab.
  private static func isHeading(_ string: NSString, at location: Int) -> Bool {
    var index = location
    while index < string.length, string.character(at: index) == 0x23 { index += 1 }
    guard index > location, index - location <= 6, index < string.length else { return false }
    let next = string.character(at: index)
    return next == 0x20 || next == 0x09
  }
}
