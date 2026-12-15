// The ⌘K command palette (Figma 138E / 140H, the Electron app's CommandPalette.tsx): one Liquid Glass panel 640 wide,
// centred 110 pt below the window's top edge, a search field over the results grouped 会话 / 操作 / Git / 历史. Typing filters and puts the
// selection back on the first row; ↑ / ↓ (also Tab / ⇧Tab, ⌃N / ⌃J, ⌃P / ⌃K) move it, stopping at both ends; ⏎ runs it
// and closes; Esc, ⌘K or a click outside closes. Keys an input method is composing with stay with the input method.
import AppKit
import SwiftUI
import WaviKit

/// The palette's query and selection; fresh each time the palette opens, as in the Electron app.
@MainActor
@Observable
final class PaletteModel {
  private(set) var entries: [PaletteEntry]
  private(set) var query = ""
  private(set) var results: [RankedEntry]
  private(set) var selected = 0

  init(entries: [PaletteEntry]) {
    self.entries = entries
    results = PaletteMatch.rank(entries, "")
  }

  func search(_ text: String) {
    guard text != query else { return }
    query = text
    results = PaletteMatch.rank(entries, text)
    selected = 0
  }

  /// New entries (a session closed while the palette is open): the query stays, the selection stays in range.
  func replace(_ entries: [PaletteEntry]) {
    self.entries = entries
    results = PaletteMatch.rank(entries, query)
    selected = min(selected, max(results.count - 1, 0))
  }

  func step(_ direction: Int) {
    selected = PaletteMatch.step(selected, count: results.count, by: direction)
  }

  func select(_ index: Int) {
    if results.indices.contains(index) { selected = index }
  }

  var current: PaletteEntry? { results.indices.contains(selected) ? results[selected].entry : nil }
}

struct CommandPalette: View {
  @Binding var selection: SidebarSelection?
  @Binding var selectedTab: String
  @State private var model: PaletteModel
  @Environment(Overlays.self) private var overlays
  @Environment(GitButtons.self) private var gitButtons
  @Environment(\.colorScheme) private var colorScheme
  private let state: ShellState
  private let closed: Set<String>
  /// The window's commands: the actions run what the menus run.
  private let commands: WindowCommands
  private let opener: ProjectOpener
  /// The project new sessions start in, by id.
  private let project: String?
  private let context: PaletteContext
  /// 历史's rows, after the sessions and actions.
  private let history: [PaletteEntry]

  init(
    state: ShellState, closed: Set<String>, selection: Binding<SidebarSelection?>, selectedTab: Binding<String>,
    commands: WindowCommands, opener: ProjectOpener, project: Project?, context: PaletteContext,
    history: [PaletteEntry] = []
  ) {
    _selection = selection
    _selectedTab = selectedTab
    self.state = state
    self.closed = closed
    self.commands = commands
    self.opener = opener
    self.project = project?.id
    self.context = context
    self.history = history
    let model = PaletteModel(entries: state.paletteEntries(without: closed, context) + history)
    #if DEBUG
      if PaletteHistoryPreview.requested { model.search(String(ui: "历史")) }
    #endif
    _model = State(initialValue: model)
  }

  var body: some View {
    ZStack(alignment: .top) {
      // A click anywhere outside the panel closes it, as the Electron app's scrim does (138E draws no dimming).
      OutsideClick { overlays.palette = false }
      panel
        .padding(.top, 110)
    }
    .ignoresSafeArea()
    // Read live: a session closed while the palette is open leaves it.
    .onChange(of: closed) { _, closed in model.replace(state.paletteEntries(without: closed, context) + history) }
  }

  private var panel: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Image(systemName: "magnifyingglass")
          .font(.system(size: 20))
          .foregroundStyle(.primary)
        PaletteSearchField(model: model, run: { run(model.current) }, close: { overlays.palette = false })
      }
      .frame(height: 26)
      .padding(.horizontal, 12)
      .padding(.top, 8)
      .padding(.bottom, 12)
      Divider()
      PaletteResults(model: model, run: run)
    }
    .padding(8)
    .frame(width: 640)
    .contentShape(.rect(cornerRadius: 26))
    // Figma 140H's dark glass is #0F0F0F, the system's #1C1C1C: black at 50 % under it, as the composer's.
    .background(Color.black.opacity(colorScheme == .dark ? 0.5 : 0), in: .rect(cornerRadius: 26))
    .glassEffect(.regular, in: .rect(cornerRadius: 26))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text("命令面板"))
  }

  /// Closes first, then acts, so a sheet the entry opens is not under the palette.
  private func run(_ entry: PaletteEntry?) {
    guard let entry else { return }
    overlays.palette = false
    switch entry.target {
    case .session(let id):
      selectedTab = id
      selection = .session(id)
    case .newSession:
      overlays.newSession = true
    case .newAgent(let kind):
      if let project { opener.start(project: project, kind: kind) }
    case .openProject:
      opener.pick()
    case .schedules:
      commands.schedules()
    case .toggleBoard:
      commands.toggleBoard()
    case .toggleSidebar:
      commands.toggleSidebar()
    case .toggleInspector:
      // The panel floats in the session screen: from the board it opens on the session last shown.
      if selection == .overview, !selectedTab.isEmpty { selection = .session(selectedTab) }
      commands.toggleInspector?()
    case .settings:
      overlays.settings = true
    case .git(let step):
      if let place = gitButtons.place(selectedTab), gitButtons.running[place.path] == nil {
        Task { await gitButtons.run(step, place) }
      }
    case .archived(let worktree):
      Task { await gitButtons.restore(worktree) }
    }
  }
}

/// The layer under the panel: a mouse-down there closes the palette, also as the click that brings the window
/// forward (the Electron app's scrim closes on mouse-down).
private struct OutsideClick: NSViewRepresentable {
  let action: () -> Void

  func makeNSView(context: Context) -> ClickView { ClickView() }

  func updateNSView(_ view: ClickView, context: Context) { view.action = action }

  final class ClickView: NSView {
    var action: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { action?() }
  }
}

/// The grouped rows under the field, as tall as their content up to 400 pt, then scrolling with the selection kept in
/// view.
private struct PaletteResults: View {
  let model: PaletteModel
  let run: (PaletteEntry?) -> Void

  private static let rowHeight: CGFloat = 36
  private static let headerHeight: CGFloat = 26
  private static let topInset: CGFloat = 6
  private static let bottomInset: CGFloat = 6
  private static let maxHeight: CGFloat = 400

  var body: some View {
    let results = model.results
    if results.isEmpty {
      Text("没有匹配项")
        .font(.system(size: 13))
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    } else {
      ScrollViewReader { scroll in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(results.indices, id: \.self) { index in
              let item = results[index]
              if index == 0 || results[index - 1].entry.section != item.entry.section {
                SectionTitle(section: item.entry.section)
                  .frame(height: Self.headerHeight)
              }
              PaletteRow(item: item, selected: index == model.selected)
                .frame(height: Self.rowHeight)
                .id(item.entry.id)
                .onContinuousHover { phase in
                  if case .active = phase, model.selected != index { model.select(index) }
                }
                .onTapGesture { run(item.entry) }
            }
          }
          .padding(.top, Self.topInset)
          .padding(.bottom, Self.bottomInset)
        }
        .frame(height: listHeight(results))
        .onChange(of: model.selected) { _, index in
          if results.indices.contains(index) { scroll.scrollTo(results[index].entry.id) }
        }
      }
    }
  }

  /// The list's height: all of it up to 400, otherwise cut after the last whole row that fits, so no row shows half
  /// (Figma 138E ends on a whole row).
  private func listHeight(_ results: [RankedEntry]) -> CGFloat {
    var height = Self.topInset
    var fits = height
    for index in results.indices {
      if index == 0 || results[index - 1].entry.section != results[index].entry.section { height += Self.headerHeight }
      height += Self.rowHeight
      if height + Self.bottomInset <= Self.maxHeight { fits = height }
    }
    return height + Self.bottomInset <= Self.maxHeight ? height + Self.bottomInset : fits + Self.bottomInset
  }
}

private struct SectionTitle: View {
  let section: PaletteSection

  var body: some View {
    Text(
      section == .sessions ? "会话" : section == .actions ? "操作" : section == .git ? LocalizedStringKey("Git") : "历史"
    )
    .font(.system(size: 11, weight: .semibold))
    .foregroundStyle(.secondary)
    .padding(.leading, 10)
    .padding(.top, 8)
    .padding(.bottom, 4)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityAddTraits(.isHeader)
  }
}

/// One row (Figma Palette Row): leading 16 × 16 · title · detail · shortcut; the selected row on the vibrant fill.
private struct PaletteRow: View {
  let item: RankedEntry
  let selected: Bool

  var body: some View {
    let entry = item.entry
    HStack(spacing: 10) {
      switch entry.leading {
      case .status(let status):
        StatusGlyph(status: status)
      case .symbol(let name):
        Image(systemName: name)
          .font(.system(size: 13))
          .frame(width: 16, height: 16)
      }
      Text(highlighted(entry.title, item.ranges["title"]))
        .foregroundStyle(.primary)
        .layoutPriority(1)
      if !entry.detail.isEmpty {
        Text(highlighted(entry.detail, item.ranges[entry.detailKey]))
          .foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
      if let shortcut = entry.shortcut {
        Text(verbatim: shortcut)
          .foregroundStyle(.tertiary)
      }
    }
    .font(.system(size: 13))
    .lineLimit(1)
    .padding(.horizontal, 10)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(selected ? Color(nsColor: .paletteSelection) : .clear, in: .rect(cornerRadius: 10))
    .contentShape(.rect)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
  }

  /// Matched characters in semibold: weight only, so a highlight never reads as a second colour.
  private func highlighted(_ text: String, _ ranges: [Range<Int>]?) -> AttributedString {
    guard let ranges, !ranges.isEmpty else { return AttributedString(text) }
    let characters = Array(text)
    var out = AttributedString()
    var at = 0
    for range in ranges where range.lowerBound >= at && range.upperBound <= characters.count {
      out += AttributedString(String(characters[at..<range.lowerBound]))
      var hit = AttributedString(String(characters[range]))
      hit.font = .system(size: 13, weight: .semibold)
      out += hit
      at = range.upperBound
    }
    out += AttributedString(String(characters[at...]))
    return out
  }
}

extension NSColor {
  /// The selected row (Figma fills vibrant / secondary): the label colour at 10 % in light, white at 8 % in dark.
  /// The highlighted row (140H: #141414 on the dark panel's #0F0F0F, #E6E6E6 on the light one's #FBFBFB): a faint lift in
  /// dark, not the white 8 % that came out #2F.
  static let paletteSelection = NSColor(name: "paletteSelection") { appearance in
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      ? NSColor(white: 1, alpha: 0.03) : NSColor(white: 0, alpha: 0.085)
  }
}

/// The search field: an AppKit text field, so an input method composes in it as anywhere on the Mac, and the palette's
/// keys arrive as the commands the input method did not take (`doCommandBy`).
struct PaletteSearchField: NSViewRepresentable {
  let model: PaletteModel
  let run: () -> Void
  let close: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> PaletteTextField {
    let field = PaletteTextField()
    field.isBordered = false
    field.isBezeled = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = .systemFont(ofSize: 20)
    field.textColor = ComposerTextView.textColor
    field.cell?.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.placeholderAttributedString = NSAttributedString(
      string: String(ui: "跳转到会话或运行操作…"),
      attributes: [.font: NSFont.systemFont(ofSize: 20), .foregroundColor: PaletteTextField.placeholderColor])
    field.setAccessibilityLabel(String(ui: "搜索会话和操作"))
    field.delegate = context.coordinator
    return field
  }

  func updateNSView(_ field: PaletteTextField, context: Context) {
    context.coordinator.parent = self
  }

  static func dismantleNSView(_ field: PaletteTextField, coordinator: Coordinator) {
    field.restoreFocus()
  }

  @MainActor
  final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: PaletteSearchField
    var model: PaletteModel { parent.model }

    init(_ parent: PaletteSearchField) { self.parent = parent }

    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      model.search(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      // While an input method composes, ↑ / ↓ / ⏎ / Esc are its own (the Electron app's isImeEvent).
      if textView.hasMarkedText() { return false }
      if let direction = Self.controlStep((textView as? PaletteFieldEditor)?.key) {
        model.step(direction)
        return true
      }
      switch selector {
      case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)):
        model.step(1)
      case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)):
        model.step(-1)
      case #selector(NSResponder.insertNewline(_:)):
        parent.run()
      case #selector(NSResponder.cancelOperation(_:)):
        parent.close()
      default:
        return false
      }
      return true
    }

    /// ⌃N / ⌃J next and ⌃P / ⌃K previous, as in the Electron app (⌃K would otherwise delete to the line's end).
    private static func controlStep(_ event: NSEvent?) -> Int? {
      guard let event, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .control
      else { return nil }
      switch event.charactersIgnoringModifiers?.lowercased() {
      case "n", "j": return 1
      case "p", "k": return -1
      default: return nil
      }
    }
  }
}

/// Takes the keyboard when the palette opens and gives it back on close to the view that had it, if that view is
/// still in the window (a session picked from the palette replaces the one that was shown).
final class PaletteTextField: NSTextField {
  override class var cellClass: AnyClass? {
    get { PaletteFieldCell.self }
    set {}
  }

  private weak var previous: NSResponder?
  private weak var host: NSWindow?

  /// The tertiary label colour as outside the glass (see ComposerTextView.textColor).
  static let placeholderColor = NSColor(name: nil) { appearance in
    let dark = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]).map {
      $0 == .darkAqua || $0 == .vibrantDark
    }
    var color = NSColor.tertiaryLabelColor
    NSAppearance(named: dark == true ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
      color = NSColor.tertiaryLabelColor.usingColorSpace(.sRGB) ?? .tertiaryLabelColor
    }
    return color
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard let window, host == nil else { return }
    host = window
    previous = window.firstResponder
    window.makeFirstResponder(self)
  }

  func restoreFocus() {
    guard let host, let view = previous as? NSView, view.window === host else { return }
    host.makeFirstResponder(view)
  }
}

/// Gives the search field its own field editor, so the palette can read the key behind a command.
final class PaletteFieldCell: NSTextFieldCell {
  private let editor: PaletteFieldEditor = {
    let editor = PaletteFieldEditor()
    editor.isFieldEditor = true
    editor.isRichText = false
    return editor
  }()

  override func fieldEditor(for controlView: NSView) -> NSTextView? { editor }
}

/// The search field's editor: keeps the key being handled while the input method and the key bindings turn it into a
/// command, so ⌃J (bound to nothing) and ⌃K (bound to delete to the end) can move the selection as in the Electron app.
final class PaletteFieldEditor: NSTextView {
  private(set) var key: NSEvent?

  override func keyDown(with event: NSEvent) {
    key = event
    defer { key = nil }
    super.keyDown(with: event)
  }
}
