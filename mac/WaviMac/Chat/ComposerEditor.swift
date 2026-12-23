// The composer's text field (src/renderer/gui/ComposerEditor.tsx): an NSTextView, so input methods, dictation and the
// system's text services work as in any Mac text field. Keys as model.ts `composerKey` (see `Key`); a key an input
// method is composing with is always the input method's. Pasted or dropped files and pictures become attachments
// instead of text. In a GUI session's composer (`ComposerActions.markdown`) the text is Markdown as typed (Figma 147D):
// ⇧⏎ in a list starts the next item, ⏎ inside a code fence is a new line, and fenced code is set in the code font;
// while the `/` menu is open, ↑↓ ⏎ ⇥ ⎋ are its keys.
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WaviKit

struct ComposerEditor: NSViewRepresentable {
  @Binding var text: String
  /// Shown while the field is empty (「回复」).
  let placeholder: String
  /// What the editor asks of the composer.
  let actions: ComposerActions
  @Environment(\.chatWeight) private var weight
  @Environment(\.chatSize) private var size
  /// False in a chat the session screen keeps off screen (SessionDetail): the text view is out of the window then, so
  /// no key, focus or lookup reaches it; it comes back as it was.
  @Environment(\.sessionShown) private var shown

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    #if DEBUG
      SwitchCounts.note(.composerMade)
    #endif
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.borderType = .noBorder
    let view = ComposerTextView()
    view.delegate = context.coordinator
    view.isRichText = false
    view.importsGraphics = false
    view.allowsUndo = true
    view.drawsBackground = false
    let font = ComposerTextView.font(weight, size)
    view.font = font
    view.chatSize = size
    view.textColor = ComposerTextView.textColor
    view.textContainerInset = ComposerTextView.inset(font, size)
    view.textContainer?.lineFragmentPadding = 0
    view.textContainer?.widthTracksTextView = true
    view.isVerticallyResizable = true
    view.isHorizontallyResizable = false
    view.autoresizingMask = [.width]
    view.defaultParagraphStyle = ComposerTextView.paragraph(font, size)
    view.typingAttributes = ComposerTextView.attributes(font, size)
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.registerForDraggedTypes([.fileURL])
    view.string = text
    view.actions = actions
    view.placeholder = placeholder
    actions.anchor?.view = view
    context.coordinator.view = view
    scroll.documentView = shown ? view : nil
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let view = context.coordinator.view else { return }
    if !shown, scroll.documentView != nil {
      // A composition going on goes with the screen, as when the composer was made anew for each showing: the field
      // is the draft again (an input method left out of the window keeps no say over it).
      if view.hasMarkedText() {
        view.inputContext?.discardMarkedText()
        view.unmarkText()
        view.string = text
        view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
      }
      scroll.documentView = nil
    } else if shown, scroll.documentView !== view {
      scroll.documentView = view
    }
    context.coordinator.parent = self
    view.actions = actions
    actions.anchor?.view = view
    view.placeholder = placeholder
    view.apply(weight: weight, size: size)
    // Only text changed from outside (a send) is written back; while an input method
    // composes, the view's own string is ahead of the binding and must stay.
    if view.string != text, !view.hasMarkedText() {
      view.string = text
      view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
      view.styleCode()
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
    guard let view = context.coordinator.view, let width = proposal.width else { return nil }
    return CGSize(width: width, height: view.fittingHeight(width: width))
  }

  @MainActor
  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: ComposerEditor
    /// The text view, also while it is out of the window.
    var view: ComposerTextView?

    init(_ parent: ComposerEditor) { self.parent = parent }

    func textDidChange(_ notification: Notification) {
      guard let view = notification.object as? NSTextView else { return }
      parent.text = view.string
    }
  }
}

/// What the editor's keys and drops ask the composer to do.
struct ComposerActions {
  var send: () -> Void = {}
  /// A turn is running, so Esc stops it.
  var busy: () -> Bool = { false }
  var stop: () -> Void = {}
  var attach: ([AttachmentState]) -> Void = { _ in }
  /// A key for the card waiting above the composer, asked while the field is empty; true when the card took it.
  var card: (PromptKey) -> Bool = { _ in false }
  /// A key of the `/` menu; true when the menu took it (it is open).
  var menu: (ComposerMenuKey) -> Bool = { _ in false }
  /// The text is Markdown as typed: list items go on, code fences keep ⏎ and the code font.
  var markdown = false
  /// Where the text view is, for the composer to ask where its first line is (the send motion).
  var anchor: ComposerAnchor?
  /// The GUI session this composer writes to: it takes the keyboard when that session is shown (SessionFocus).
  var session: String?
}

enum ComposerMenuKey {
  case up
  case down
  case pick
  case close
}

/// The composer's text view, held weakly, for the send motion's starting point.
@MainActor
final class ComposerAnchor {
  weak var view: NSTextView?

  /// The first line's top-left in screen points (y up), as the message's bubble lines up with it.
  var firstLine: CGPoint? {
    guard let view, let window = view.window else { return nil }
    let origin = view.textContainerOrigin
    // A flipped text view: the first line starts at its top, half the line's spacing above the text.
    let inWindow = view.convert(NSPoint(x: origin.x, y: origin.y - view.textContainerInset.height), to: nil)
    return window.convertPoint(toScreen: inWindow)
  }
}

final class ComposerTextView: NSTextView {
  /// 设置 · 外观's 字重 and 对话字号, as the transcript's body.
  static func font(_ weight: Int, _ size: Double) -> NSFont {
    .systemFont(ofSize: ChatSize.points(size), weight: ChatWeight.nsFont(weight))
  }
  /// 19 pt lines at the default size, as the transcript (Figma `Wavi/Transcript/Regular`), the text in the middle of
  /// its line: each line is the font's own height (a CJK fallback font held to it), the rest of the 19 is spacing
  /// between lines, and half of it above the first line and below the last is the view's `inset`. A line held taller by
  /// `minimumLineHeight` puts all the extra above the text, and the caret, which spans the line from its top, stood
  /// above the text.
  static func paragraph(_ font: NSFont, _ size: Double) -> NSParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.minimumLineHeight = textHeight(font)
    style.maximumLineHeight = textHeight(font)
    style.lineSpacing = ChatSize.lineHeight(size) - textHeight(font)
    return style
  }
  /// Half the spacing between lines, above the first and below the last (`paragraph`).
  static func inset(_ font: NSFont, _ size: Double) -> NSSize {
    NSSize(width: 0, height: (ChatSize.lineHeight(size) - textHeight(font)) / 2)
  }
  private static func textHeight(_ font: NSFont) -> CGFloat { font.ascender - font.descender + font.leading }
  /// The label colour as outside the glass: the glass gives the field a vibrant appearance, where `labelColor` is a
  /// lighter grey made for blending (measured 72 on white against the SwiftUI labels' 0), and a text view does not blend.
  static let textColor = NSColor(name: nil) { appearance in
    let dark = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]).map {
      $0 == .darkAqua || $0 == .vibrantDark
    }
    var color = NSColor.labelColor
    NSAppearance(named: dark == true ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
      color = NSColor.labelColor.usingColorSpace(.sRGB) ?? .labelColor
    }
    return color
  }
  static func attributes(_ font: NSFont, _ size: Double) -> [NSAttributedString.Key: Any] {
    [.font: font, .paragraphStyle: paragraph(font, size), .foregroundColor: textColor]
  }
  /// The field grows with its text up to this many lines, then scrolls.
  static let maxLines: CGFloat = 10

  var actions = ComposerActions()
  /// ⏎ without ⌘ makes a new line instead of sending (the new-session sheet's task field, a textarea in Electron).
  var returnMakesNewLine = false
  var placeholder = "" {
    didSet { if placeholder != oldValue { needsDisplay = true } }
  }

  /// The composer's own keys (model.ts `composerKey`), for a key no input method is composing with: ⏎ and ⌘⏎ send,
  /// ⇧⏎ / ⌥⏎ / ⌘⇧⏎ make a new line, ⌃⏎ does nothing, Esc stops a running turn and does nothing otherwise.
  enum Key: Equatable {
    case send
    case newline
    case stop
    /// Taken, with no effect.
    case none
  }

  /// What a key does; nil for a key the text view handles as always.
  static func key(code: UInt16, modifiers: NSEvent.ModifierFlags, busy: Bool) -> Key? {
    switch code {
    case 36, 76:  // Return, keypad Enter
      if modifiers.contains(.command) && !modifiers.contains(.shift) { return .send }
      if !modifiers.isDisjoint(with: [.shift, .option]) { return .newline }
      if modifiers.contains(.control) { return Key.none }
      return .send
    case 53:  // Esc: stops a running turn; otherwise not the composer's (model.ts composerKey returns null).
      return busy ? .stop : nil
    default:
      return nil
    }
  }

  /// The `/` menu's key for a key event, nil for any other key.
  static func menuKey(code: UInt16, modifiers: NSEvent.ModifierFlags) -> ComposerMenuKey? {
    switch code {
    case 126: .up
    case 125: .down
    case 36, 76: modifiers.contains(.shift) ? nil : .pick
    case 48: .pick  // Tab
    case 53: .close
    default: nil
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil, let session = actions.session { SessionFocus.chatAppeared(self, session: session) }
  }

  override func keyDown(with event: NSEvent) {
    if !hasMarkedText(), let key = Self.menuKey(code: event.keyCode, modifiers: event.modifierFlags),
      actions.menu(key)
    {
      return
    }
    // A card waits: with the field empty, ⏎ / Esc / 1–9 / ↑↓ are the card's first (Composer.tsx `cardKey`).
    if string.isEmpty, !hasMarkedText(), let key = PromptKey(event), actions.card(key) { return }
    // While an input method composes, every key is its own: ⏎ confirms the text, Esc cancels it.
    guard !hasMarkedText(),
      let key = Self.key(code: event.keyCode, modifiers: event.modifierFlags, busy: actions.busy())
    else {
      // An idle Esc goes on up the responder chain: NSTextView's own Esc would open its completion list.
      if event.keyCode == 53, !hasMarkedText() {
        nextResponder?.keyDown(with: event)
        return
      }
      return super.keyDown(with: event)
    }
    switch key {
    case .send where returnMakesNewLine && !event.modifierFlags.contains(.command):
      insertNewlineIgnoringFieldEditor(nil)
    // ⏎ inside a code fence is the code's new line (model.ts composerKey `inCode`).
    case .send
    where actions.markdown && !event.modifierFlags.contains(.command)
      && ChatMarkdown.inCodeFence(string, caret: selectedRange().location):
      insertNewlineIgnoringFieldEditor(nil)
    case .send: actions.send()
    case .newline where actions.markdown: continueList()
    case .newline: insertNewlineIgnoringFieldEditor(nil)
    case .stop: actions.stop()
    case .none: break
    }
  }

  /// Each composer keeps its own undo history: the window's would carry one session's edits into another's text.
  private let ownUndoManager = UndoManager()
  override var undoManager: UndoManager? { ownUndoManager }

  /// 设置 · 外观's 字重 and 对话字号, applied to the text already typed as well.
  func apply(weight: Int, size: Double) {
    let font = Self.font(weight, size)
    guard self.font != font else { return }
    self.font = font
    chatSize = size
    textContainerInset = Self.inset(font, size)
    defaultParagraphStyle = Self.paragraph(font, size)
    typingAttributes = Self.attributes(font, size)
    if let storage = textStorage, storage.length > 0 {
      storage.addAttributes(
        [.font: font, .paragraphStyle: Self.paragraph(font, size)], range: NSRange(location: 0, length: storage.length))
    }
    styleCode()
    invalidateIntrinsicContentSize()
    needsDisplay = true
  }

  /// The size the text is drawn at.
  fileprivate var chatSize = ChatSize.standard

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard string.isEmpty, !hasMarkedText() else { return }
    // In the field's own font and lines, where the text will be: the task fields keep theirs (SF Pro 13 on 16).
    var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.tertiaryLabelColor]
    attributes[.font] = font ?? Self.font(ChatWeight.stored, chatSize)
    attributes[.paragraphStyle] = defaultParagraphStyle
    (placeholder as NSString).draw(
      at: NSPoint(x: textContainerOrigin.x, y: textContainerOrigin.y), withAttributes: attributes)
  }

  override func didChangeText() {
    super.didChangeText()
    styleCode()
    needsDisplay = true
  }

  /// ⇧⏎ in a list item starts the next one (the same bullet, the next number, an empty task box); in an empty item it
  /// takes the marker away and the list ends; elsewhere a new line.
  private func continueList() {
    let caret = selectedRange()
    let text = string as NSString
    let lineStart = text.lineRange(for: NSRange(location: caret.location, length: 0)).location
    let line = text.substring(with: NSRange(location: lineStart, length: caret.location - lineStart))
    switch ChatMarkdown.continuation(of: line) {
    case nil: insertNewlineIgnoringFieldEditor(nil)
    case ""?: insertText("", replacementRange: NSRange(location: lineStart, length: NSMaxRange(caret) - lineStart))
    case let next?: insertText("\n" + next, replacementRange: caret)
    }
  }

  /// Fenced code in the code font, the rest in the body's (a Markdown composer only).
  func styleCode() {
    guard actions.markdown, let storage = textStorage, !hasMarkedText() else { return }
    let body = font ?? Self.font(ChatWeight.stored, chatSize)
    let code = NSFont.monospacedSystemFont(ofSize: body.pointSize - 1, weight: .regular)
    let text = storage.string as NSString
    var fences: [NSRange] = []
    var open: Int?
    let all = NSRange(location: 0, length: text.length)
    text.enumerateSubstrings(in: all, options: [.byLines, .substringNotRequired]) { _, line, enclosing, _ in
      let trimmed = text.substring(with: line).trimmingCharacters(in: .whitespaces)
      guard trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") else { return }
      if let start = open {
        fences.append(NSRange(location: start, length: NSMaxRange(enclosing) - start))
        open = nil
      } else {
        open = line.location
      }
    }
    if let start = open { fences.append(NSRange(location: start, length: text.length - start)) }
    storage.beginEditing()
    storage.addAttribute(.font, value: body, range: NSRange(location: 0, length: storage.length))
    for range in fences { storage.addAttribute(.font, value: code, range: range) }
    storage.endEditing()
  }

  /// The height the text takes at `width`: one line at least, `maxLines` at most. Measured on the text, not the view's
  /// own container, which tracks the view's width (SwiftUI also asks about widths it never gives, 0 among them).
  func fittingHeight(width: CGFloat) -> CGFloat {
    guard width > 0, let text = textStorage, text.length > 0 else { return ChatSize.lineHeight(chatSize) }
    var height = text.boundingRect(
      with: NSSize(width: width, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading]
    ).height
    let line = ChatSize.lineHeight(chatSize)
    // A trailing new line starts a line the measurement leaves out; the inset is above the first line and below the last.
    if string.hasSuffix("\n") { height += line }
    height += textContainerInset.height * 2
    return min(max((height - 0.01).rounded(.up), line), line * Self.maxLines)
  }

  override func doCommand(by selector: Selector) {
    // A key that reaches here while text is still marked was not taken by an input method: it ends the composition
    // and does nothing else, so composing never sends.
    if hasMarkedText(), selector == #selector(insertNewline(_:)) {
      unmarkText()
    } else {
      super.doCommand(by: selector)
    }
  }

  // MARK: - Files and pictures

  // A plain-text view enables Paste only when the pasteboard has text, so a picture alone (a screenshot copied with
  // ⌃⇧⌘4) would leave ⌘V dead before `paste` ran.
  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    if item.action == #selector(paste(_:)), Self.carriesAttachments(.general) { return true }
    return super.validateUserInterfaceItem(item)
  }

  override func paste(_ sender: Any?) {
    let attachments = Self.attachments(from: .general)
    if attachments.isEmpty {
      pasteAsPlainText(sender)
    } else {
      actions.attach(attachments)
    }
  }

  // Files are taken whole as attachments; a plain-text view would otherwise refuse them or insert their paths. Pictures
  // dragged as data (an image out of a browser) are no type a plain text view registers for.
  override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
    super.acceptableDragTypes + Self.pictureTypes
  }

  static let pictureTypes: [NSPasteboard.PasteboardType] = [
    .png, .tiff, .init("public.jpeg"), .init("com.compuserve.gif"), .init("org.webmproject.webp"),
  ]

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    Self.carriesAttachments(sender.draggingPasteboard) ? .copy : super.draggingEntered(sender)
  }

  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    Self.carriesAttachments(sender.draggingPasteboard) ? .copy : super.draggingUpdated(sender)
  }

  // A file only the app taking the drop may read (the screenshot thumbnail's `NSIRD_` folder) is gone once the drag
  // ends: it is copied first, off the main thread (`TerminalFileInput.kept`), and attached when copied.
  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    let paths = TerminalFileInput.droppedFiles(sender.draggingPasteboard)
    guard !paths.isEmpty else { return super.performDragOperation(sender) }
    let attach = actions.attach
    Task { attach(Self.attachments(await TerminalFileInput.kept(paths))) }
    return true
  }

  /// Whether a paste would bring attachments (`attachments(from:)`): files, or a picture. Reads, saves nothing.
  static func carriesAttachments(_ pasteboard: NSPasteboard) -> Bool {
    TerminalFileInput.hasFiles(pasteboard)
      || (pasteboard.pasteboardItems ?? []).contains { item in
        item.types.contains { UTType($0.rawValue)?.conforms(to: .image) == true }
      }
  }

  /// What a paste or drop carries that is not text, read as a session's terminal reads it
  /// (`TerminalFileInput.pastedPaths`, src/renderer/terminal/file-input.ts `pastedFiles`, which the GUI composer shares
  /// there too): files by their paths; else, when it has no text, pictures saved to files of Wavi's own (PNG, JPEG, GIF
  /// and WebP as they are, TIFF as PNG). Text wins over a picture, since many apps copy both together. Empty for
  /// ordinary text.
  static func attachments(from pasteboard: NSPasteboard) -> [AttachmentState] {
    attachments(TerminalFileInput.pastedPaths(pasteboard) ?? [])
  }

  /// A picture Wavi saved (`PastedImages`) is its own, removed when taken out before sending.
  private static func attachments(_ paths: [String]) -> [AttachmentState] {
    let saved = PastedImages.folder.path + "/"
    return paths.map { AttachmentState(path: $0, pasted: $0.hasPrefix(saved)) }
  }
}
