// The composer's text field (src/renderer/gui/ComposerEditor.tsx): an NSTextView, so input methods, dictation and the
// system's text services work as in any Mac text field. Keys as model.ts `composerKey` (see `Key`); a key an input
// method is composing with is always the input method's. Pasted or dropped files and pictures become attachments
// instead of text.
import AppKit
import SwiftUI
import WaviKit

struct ComposerEditor: NSViewRepresentable {
  @Binding var text: String
  /// Shown while the field is empty (「回复」).
  let placeholder: String
  /// What the editor asks of the composer.
  let actions: ComposerActions
  @Environment(\.chatWeight) private var weight
  @Environment(\.chatSize) private var size

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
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
    view.font = ComposerTextView.font(weight, size)
    view.textColor = ComposerTextView.textColor
    view.textContainerInset = .zero
    view.textContainer?.lineFragmentPadding = 0
    view.textContainer?.widthTracksTextView = true
    view.isVerticallyResizable = true
    view.isHorizontallyResizable = false
    view.autoresizingMask = [.width]
    view.defaultParagraphStyle = ComposerTextView.paragraph(size)
    view.typingAttributes = ComposerTextView.attributes(ComposerTextView.font(weight, size), size)
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.registerForDraggedTypes([.fileURL])
    view.string = text
    view.actions = actions
    view.placeholder = placeholder
    scroll.documentView = view
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let view = scroll.documentView as? ComposerTextView else { return }
    context.coordinator.parent = self
    view.actions = actions
    view.placeholder = placeholder
    view.apply(weight: weight, size: size)
    // Only text changed from outside (a send) is written back; while an input method
    // composes, the view's own string is ahead of the binding and must stay.
    if view.string != text, !view.hasMarkedText() {
      view.string = text
      view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
    guard let view = scroll.documentView as? ComposerTextView, let width = proposal.width else { return nil }
    return CGSize(width: width, height: view.fittingHeight(width: width))
  }

  @MainActor
  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: ComposerEditor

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
}

final class ComposerTextView: NSTextView {
  /// 设置 · 外观's 字重 and 对话字号, as the transcript's body.
  static func font(_ weight: Int, _ size: Double) -> NSFont {
    .systemFont(ofSize: ChatSize.points(size), weight: ChatWeight.nsFont(weight))
  }
  /// 19 pt lines at the default size, as the transcript (Figma `Wavi/Transcript/Regular`).
  static func paragraph(_ size: Double) -> NSParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.minimumLineHeight = ChatSize.lineHeight(size)
    style.maximumLineHeight = ChatSize.lineHeight(size)
    return style
  }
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
    [.font: font, .paragraphStyle: paragraph(size), .foregroundColor: textColor]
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

  override func keyDown(with event: NSEvent) {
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
    case .send: actions.send()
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
    defaultParagraphStyle = Self.paragraph(size)
    typingAttributes = Self.attributes(font, size)
    if let storage = textStorage, storage.length > 0 {
      storage.addAttributes(
        [.font: font, .paragraphStyle: Self.paragraph(size)], range: NSRange(location: 0, length: storage.length))
    }
    invalidateIntrinsicContentSize()
    needsDisplay = true
  }

  /// The size the text is drawn at (the placeholder's too).
  private var chatSize = AppSettings.defaults.appearance.chat.fontSize

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard string.isEmpty, !hasMarkedText() else { return }
    var attributes = Self.attributes(font ?? Self.font(ChatWeight.stored, chatSize), chatSize)
    attributes[.foregroundColor] = NSColor.tertiaryLabelColor
    (placeholder as NSString).draw(
      at: NSPoint(x: textContainerOrigin.x, y: textContainerOrigin.y), withAttributes: attributes)
  }

  override func didChangeText() {
    super.didChangeText()
    needsDisplay = true
  }

  /// The height the text takes at `width`: one line at least, `maxLines` at most. Measured on the text, not the view's
  /// own container, which tracks the view's width (SwiftUI also asks about widths it never gives, 0 among them).
  func fittingHeight(width: CGFloat) -> CGFloat {
    guard width > 0, let text = textStorage, text.length > 0 else { return 19 }
    var height = text.boundingRect(
      with: NSSize(width: width, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading]
    ).height
    // A trailing new line starts a line the measurement leaves out.
    if string.hasSuffix("\n") { height += 19 }
    let line = ChatSize.lineHeight(chatSize)
    return min(max(ceil(height), line), line * Self.maxLines)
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

  override func paste(_ sender: Any?) {
    let attachments = Self.attachments(from: .general)
    if attachments.isEmpty {
      pasteAsPlainText(sender)
    } else {
      actions.attach(attachments)
    }
  }

  // Files are taken whole as attachments; a plain-text view would otherwise refuse them or insert their paths.
  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    Self.hasFiles(sender.draggingPasteboard) ? .copy : super.draggingEntered(sender)
  }

  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    Self.hasFiles(sender.draggingPasteboard) ? .copy : super.draggingUpdated(sender)
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    let attachments = Self.attachments(from: sender.draggingPasteboard)
    guard !attachments.isEmpty else { return super.performDragOperation(sender) }
    actions.attach(attachments)
    return true
  }

  static func hasFiles(_ pasteboard: NSPasteboard) -> Bool {
    pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
  }

  /// What a paste or drop carries that is not text (src/renderer/terminal/file-input.ts `pastedFiles`): files by their
  /// paths; else, when it has no text, a picture saved to a file of Wavi's own. Text wins over a picture, since many
  /// apps copy both together. Empty for ordinary text.
  static func attachments(from pasteboard: NSPasteboard) -> [AttachmentState] {
    let urls =
      pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    if !urls.isEmpty { return urls.map { AttachmentState(path: $0.path) } }
    if let text = pasteboard.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return []
    }
    guard pasteboard.availableType(from: [.png, .tiff]) != nil, let image = NSImage(pasteboard: pasteboard),
      let tiff = image.tiffRepresentation,
      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
      let path = PastedImages.save(png, extension: "png")
    else { return [] }
    return [AttachmentState(path: path, pasted: true)]
  }
}
