// The sheet's AppKit controls (Figma 138F, macOS 26 kit): the pop-up button whose menu has section headers and agent
// marks, the segmented control whose selected segment is the accent colour, and the task field, which is the
// composer's text view (IME-safe; ⏎ makes a new line, ⌘⏎ creates) at a fixed height.
import AppKit
import SwiftUI
import WaviKit

/// One row of a pop-up's menu.
enum PopUpEntry: Equatable {
  case header(String)
  case separator
  case item(id: String, title: String, image: PopUpImage? = nil, enabled: Bool = true)
  /// A line that is read, not chosen (the agent menu's 「还有 N 家没装」).
  case note(String)
}

/// A menu item's leading image.
enum PopUpImage: Equatable {
  case agent(CliAgent)
  case shell
  case symbol(String)

  /// 16 pt. An agent's logo keeps its asset's rendering (PRD v1.336): its brand colours where the icon pack has them,
  /// also on a highlighted row, else a template the menu colours like the text. Crush, Droid and Auggie have no mark:
  /// their initial, a template like the symbols.
  var image: NSImage? {
    let image: NSImage?
    switch self {
    case .agent(let agent):
      if let mark = NSImage(named: "Agents/\(agent.rawValue)") {
        mark.size = NSSize(width: 16, height: 16)
        return mark
      }
      image = Self.initial(agent.spec.label)
    case .shell:
      image = NSImage(systemSymbolName: "apple.terminal", accessibilityDescription: nil)
    case .symbol(let name):
      image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }
    image?.isTemplate = true
    return image
  }

  private static func initial(_ name: String) -> NSImage {
    NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
      let text = String(name.prefix(1)) as NSString
      let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]
      let size = text.size(withAttributes: attributes)
      text.draw(
        at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attributes)
      return true
    }
  }
}

/// The kit's Pop-Up Button (Bordered Neutral): the chosen item's title, the menu opening over it. Items' images show
/// in the menu only, as 138F draws the closed button with the title alone.
struct PopUpChoice: NSViewRepresentable {
  let identifier: String
  let entries: [PopUpEntry]
  let selection: String?
  /// The button's title when no item is chosen, or when the button is off (基于 under 当前目录).
  var placeholder: String?
  var enabled = true
  /// What VoiceOver names the button (its row's label); without one it reads only the chosen title.
  var label: String?
  let choose: (String) -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSPopUpButton {
    let button = NSPopUpButton(frame: .zero, pullsDown: false)
    button.identifier = NSUserInterfaceItemIdentifier(identifier)
    button.imagePosition = .noImage
    button.target = context.coordinator
    button.action = #selector(Coordinator.picked(_:))
    button.setContentHuggingPriority(.defaultLow, for: .horizontal)
    // The frame SwiftUI gives it wins over the widest item's title and image, so the button never grows over its label.
    button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return button
  }

  func updateNSView(_ button: NSPopUpButton, context: Context) {
    context.coordinator.choose = choose
    if context.coordinator.entries != entries || context.coordinator.placeholder != placeholder {
      context.coordinator.entries = entries
      context.coordinator.placeholder = placeholder
      let menu = NSMenu()
      menu.autoenablesItems = false
      for entry in entries {
        switch entry {
        case .header(let title): menu.addItem(.sectionHeader(title: title))
        case .separator: menu.addItem(.separator())
        case .note(let text):
          let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
          item.isEnabled = false
          menu.addItem(item)
        case .item(let id, let title, let image, let enabled):
          let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
          item.representedObject = id
          item.image = image?.image
          item.isEnabled = enabled
          menu.addItem(item)
        }
      }
      if let placeholder {
        // The shown title when nothing listed is chosen; never in the open menu.
        let item = NSMenuItem(title: placeholder, action: nil, keyEquivalent: "")
        item.isHidden = true
        item.representedObject = Coordinator.placeholderID
        menu.addItem(item)
      }
      button.menu = menu
    }
    let chosen = enabled ? selection : nil
    let index = button.indexOfItem(withRepresentedObject: chosen ?? Coordinator.placeholderID)
    if index >= 0, button.indexOfSelectedItem != index { button.selectItem(at: index) }
    button.isEnabled = enabled
    if button.accessibilityLabel() != label { button.setAccessibilityLabel(label) }
  }

  @MainActor
  final class Coordinator: NSObject {
    static let placeholderID = "\u{0}placeholder"
    var entries: [PopUpEntry] = []
    var placeholder: String?
    var choose: (String) -> Void = { _ in }

    @objc func picked(_ sender: NSPopUpButton) {
      guard let id = sender.selectedItem?.representedObject as? String, id != Self.placeholderID else { return }
      choose(id)
    }
  }
}

/// The kit's Segmented Control with the chosen segment in the accent colour (Bordered Colored), segments of equal width.
struct SegmentedChoice: NSViewRepresentable {
  struct Segment: Equatable {
    let title: String
    var enabled = true
    var help: String?
  }

  let identifier: String
  let segments: [Segment]
  let selected: Int
  let choose: (Int) -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSSegmentedControl {
    let control = NSSegmentedControl()
    control.identifier = NSUserInterfaceItemIdentifier(identifier)
    control.trackingMode = .selectOne
    control.segmentDistribution = .fillEqually
    control.selectedSegmentBezelColor = .controlAccentColor
    control.target = context.coordinator
    control.action = #selector(Coordinator.picked(_:))
    return control
  }

  func updateNSView(_ control: NSSegmentedControl, context: Context) {
    context.coordinator.choose = choose
    control.segmentCount = segments.count
    for (index, segment) in segments.enumerated() {
      control.setLabel(segment.title, forSegment: index)
      control.setEnabled(segment.enabled, forSegment: index)
      control.setToolTip(segment.help, forSegment: index)
    }
    if control.selectedSegment != selected { control.selectedSegment = selected }
  }

  @MainActor
  final class Coordinator: NSObject {
    var choose: (Int) -> Void = { _ in }

    @objc func picked(_ sender: NSSegmentedControl) { choose(sender.selectedSegment) }
  }
}

/// 任务: the composer's text view (ComposerTextView: input methods own their keys; ⌘⏎ creates, ⏎ and ⇧⏎ make a new
/// line as in the Electron sheet's textarea, Esc cancels) in a field of fixed height that scrolls. It takes the keyboard
/// when the sheet opens, unless 看板 · GitHub filled it in (`takesFocus`). The composer's ComposerEditor sizes itself to
/// its text, so this hosts the same text view at the kit field's height.
struct TaskField: NSViewRepresentable {
  @Binding var text: String
  @Binding var focused: Bool
  var takesFocus = true
  let actions: ComposerActions

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.borderType = .noBorder
    let view = ComposerTextView()
    view.identifier = NSUserInterfaceItemIdentifier("newSession.task")
    view.delegate = context.coordinator
    view.isRichText = false
    view.importsGraphics = false
    view.allowsUndo = true
    view.drawsBackground = false
    view.font = Self.font
    view.textColor = .labelColor
    view.textContainerInset = .zero
    view.textContainer?.lineFragmentPadding = 0
    view.textContainer?.widthTracksTextView = true
    view.isVerticallyResizable = true
    view.isHorizontallyResizable = false
    view.autoresizingMask = [.width]
    view.defaultParagraphStyle = Self.paragraph
    view.typingAttributes = [.font: Self.font, .paragraphStyle: Self.paragraph, .foregroundColor: NSColor.labelColor]
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.string = text
    view.actions = actions
    view.returnMakesNewLine = true
    scroll.documentView = view
    context.coordinator.view = view
    // The sheet opens with the task to write (138F draws the field focused).
    DispatchQueue.main.async { [weak view, takesFocus] in
      guard takesFocus, let view, let window = view.window else { return }
      window.makeFirstResponder(view)
      view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
    }
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let view = scroll.documentView as? ComposerTextView else { return }
    context.coordinator.parent = self
    view.actions = actions
    if view.string != text, !view.hasMarkedText() {
      view.string = text
    }
  }

  /// SF Pro 13 on 16 pt lines (Figma `Body/Regular`).
  static let font = NSFont.systemFont(ofSize: 13)
  static let paragraph: NSParagraphStyle = {
    let style = NSMutableParagraphStyle()
    style.minimumLineHeight = 16
    style.maximumLineHeight = 16
    return style
  }()

  @MainActor
  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: TaskField
    private var observation: NSKeyValueObservation?
    weak var view: NSTextView? {
      didSet { observeWindow() }
    }

    init(_ parent: TaskField) { self.parent = parent }

    func textDidChange(_ notification: Notification) {
      guard let view = notification.object as? NSTextView else { return }
      parent.text = view.string
    }

    /// The focus ring follows whether the text view has the keyboard.
    private func observeWindow() {
      DispatchQueue.main.async { [weak self] in
        guard let self, let window = self.view?.window else { return }
        self.observation = window.observe(\.firstResponder, options: [.initial, .new]) { [weak self] window, _ in
          MainActor.assumeIsolated {
            guard let self else { return }
            let focused = window.firstResponder != nil && window.firstResponder === self.view
            if self.parent.focused != focused { self.parent.focused = focused }
          }
        }
      }
    }
  }
}
