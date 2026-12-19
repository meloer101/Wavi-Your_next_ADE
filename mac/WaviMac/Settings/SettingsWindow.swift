// Settings (Figma 138N): a window of its own, the section list in the floating glass sidebar and the section on the
// right (src/renderer/settings/SettingsApp.tsx). ⌘, and the sidebar's 设置 ask for it through `Overlays.settings`; Esc
// and ⌘W close it; it opens again on the section it was closed on (as System Settings). 额度, 自动化 and 手机 have no content yet.
import SwiftUI

/// The settings window's scene: one window, opened on request, never reopened at launch.
struct SettingsScene: Scene {
  static let id = "settings"

  var body: some Scene {
    Window("设置", id: Self.id) {
      SettingsWindow()
    }
    .windowStyle(.hiddenTitleBar)
    .defaultSize(width: 900, height: 720)
    .restorationBehavior(.disabled)
    // ⌘, opens it; the Window menu does not list it a second time.
    .commandsRemoved()
  }
}

extension View {
  /// Opens the settings window whenever `Overlays.settings` is set, then clears it: the flag is a request, so ⌘, opens
  /// the window again (or brings it forward) each time.
  func opensSettingsWindow() -> some View {
    modifier(SettingsOpener())
  }
}

private struct SettingsOpener: ViewModifier {
  @Environment(Overlays.self) private var overlays
  @Environment(\.openWindow) private var openWindow

  func body(content: Content) -> some View {
    content.onChange(of: overlays.settings, initial: true) { _, open in
      guard open else { return }
      openWindow(id: SettingsScene.id)
      overlays.settings = false
    }
  }
}

/// The sections, in 138N's order (the Electron app's NAV).
enum SettingsSection: String, CaseIterable, Identifiable {
  case appearance, agents, instructions, usage, worktree, automation, phone, shortcuts

  var id: Self { self }

  var title: LocalizedStringKey {
    switch self {
    case .appearance: "外观"
    case .agents: "智能体设置"
    case .instructions: "指令"
    case .usage: "额度"
    case .worktree: "Worktree"
    case .automation: "自动化"
    case .phone: "手机"
    case .shortcuts: "快捷键"
    }
  }

  var symbol: String {
    switch self {
    case .appearance: "circle.lefthalf.filled"
    case .agents: "cpu"
    case .instructions: "text.document"
    case .usage: "gauge.with.needle"
    case .worktree: "arrow.trianglehead.branch"
    case .automation: "clock"
    case .phone: "iphone"
    case .shortcuts: "command"
    }
  }
}

struct SettingsWindow: View {
  static let sectionKey = "settings.section"
  /// The section shown, kept when the window closes: reopening returns to it.
  @AppStorage(Self.sectionKey) private var section = SettingsSection.appearance
  @Environment(\.dismissWindow) private var dismissWindow

  var body: some View {
    NavigationSplitView(columnVisibility: .constant(.all)) {
      SettingsNav(section: $section)
        .toolbar(removing: .sidebarToggle)
        // A toolbar, as the main window has one: with it the sidebar's panel runs to the window's top and holds the
        // window controls (Figma 141A), not below a title bar strip.
        .toolbar { ToolbarSpacer(.flexible) }
        .navigationSplitViewColumnWidth(min: 220, ideal: 220, max: 220)
    } detail: {
      ScrollView {
        Group {
          switch section {
          case .appearance: AppearancePane()
          case .agents: AgentsPane()
          case .instructions: InstructionsPane()
          case .worktree: WorktreePane()
          case .shortcuts: ShortcutsPane()
          case .automation: AutomationPane()
          case .phone: PhonePane()
          case .usage: UsagePane()
          default: SettingsPane(title: section.title) {}
          }
        }
        .padding(.horizontal, 28)
        .padding(.top, 18)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .ignoresSafeArea(.container, edges: .top)
      .background(Color(nsColor: SettingsColors.content).ignoresSafeArea())
    }
    .frame(minWidth: 760, minHeight: 520)
    // 设置 · 外观 · 界面语言: every Text in the window looks its string up in it, and switches with it.
    .environment(\.locale, AppLang.locale(AppLang.shared.lang))
    .background {
      // Esc closes settings, as the Electron dialog does (a menu open in the pane takes its own Esc first).
      Button("关闭设置") { dismissWindow(id: SettingsScene.id) }
        .keyboardShortcut(.cancelAction)
        .opacity(0)
        .accessibilityHidden(true)
      // ⌘W too: the File menu's ⌘W is 关闭会话 (WindowCommands), which has nothing to close here, and the key window
      // gets a key equivalent before the menus do.
      Button("关闭设置") { dismissWindow(id: SettingsScene.id) }
        .keyboardShortcut("w")
        .opacity(0)
        .accessibilityHidden(true)
    }
    #if DEBUG
      .onChange(of: section, initial: true) { _, shown in SettingsProbe.section = shown }
    #endif
  }
}

/// The section list: a row per section on the Sidebar Item component's grey pill, the symbol in the accent colour when
/// selected (138N). ↑ / ↓ move the selection; the list keeps the keyboard focus.
private struct SettingsNav: View {
  @Binding var section: SettingsSection
  @FocusState private var focused: Bool

  var body: some View {
    // A stack, not a sidebar List: the List spaced its rows 40 apart whatever the row height and insets said; 138N's
    // Nav rows are 32 high, 2 between.
    ScrollView {
      VStack(alignment: .leading, spacing: 2) {
        ForEach(SettingsSection.allCases) { item in
          NavItem(section: item, selected: item == section) {
            section = item
            focused = true
          }
        }
      }
      // The pill 18 from the sidebar's sides; the first row 48 below the panel's top, under the window controls.
      .padding(.horizontal, 16)
      .padding(.top, 48)
    }
    .scrollBounceBehavior(.basedOnSize)
    .ignoresSafeArea(.container, edges: .top)
    // The main window's panel over the glass (Figma 141A: #131313 in dark, darker than the content; #F8F8F8 in light).
    .background { SidebarPanel().ignoresSafeArea() }
    .focusable()
    // Arrow keys still move through the sections; System Settings draws no ring around its sidebar either.
    .focusEffectDisabled()
    .focused($focused)
    .defaultFocus($focused, true)
    // onKeyPress, not onMoveCommand: the list's table view takes the move commands before SwiftUI sees them.
    .onKeyPress(keys: [.upArrow, .downArrow]) { press in
      let all = SettingsSection.allCases
      let index = all.firstIndex(of: section) ?? 0
      section = all[min(max(index + (press.key == .upArrow ? -1 : 1), 0), all.count - 1)]
      return .handled
    }
    .onAppear { focused = true }
    #if DEBUG
      .onGeometryChange(for: CGRect.self) {
        $0.frame(in: .global)
      } action: {
        SettingsProbe.list = $0
      }
      .onChange(of: focused, initial: true) { _, now in SettingsProbe.listFocused = now }
    #endif
  }
}

/// One section row (Figma Sidebar Item, Medium, Symbol): 32 high, a 22 pt symbol column, 13 pt medium label.
private struct NavItem: View {
  let section: SettingsSection
  let selected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Image(systemName: section.symbol)
          .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
          .frame(width: 22)
        Text(section.title)
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .font(.system(size: 13, weight: .medium))
      .padding(.leading, 8)
      .padding(.trailing, 10)
      .frame(height: 32)
      .background(
        Color(nsColor: SidebarPanelStyle.selection).opacity(selected ? 1 : 0), in: .rect(cornerRadius: 8)
      )
      .contentShape(.rect)
      #if DEBUG
        .onGeometryChange(for: CGRect.self) {
          $0.frame(in: .global)
        } action: { frame in
          if section == .appearance { SettingsProbe.firstItem = frame }
        }
      #endif
    }
    .buttonStyle(.stateRow(radius: 8))
    .padding(.horizontal, 2)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// A section's page: its name in 13 pt bold, then its groups.
struct SettingsPane<Content: View>: View {
  let title: LocalizedStringKey
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 24) {
      Text(title)
        .font(.system(size: 13, weight: .bold))
        #if DEBUG
          .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
          } action: {
            SettingsProbe.title = $0
          }
        #endif
      VStack(alignment: .leading, spacing: 26) { content }
    }
  }
}

/// A titled group of rows on a quinary fill, radius 12, no separators (138N Group).
struct SettingsGroup<Content: View>: View {
  let title: LocalizedStringKey
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(title)
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.secondary)
      VStack(spacing: 0) { content }
        .padding(.vertical, 4)
        .background(Color(nsColor: SettingsColors.group), in: .rect(cornerRadius: 12))
    }
  }
}

/// A row: the label on the left, its control on the right, 36 high.
struct SettingsRow<Control: View>: View {
  let label: LocalizedStringKey
  @ViewBuilder let control: Control

  var body: some View {
    HStack(spacing: 12) {
      Text(label)
        .font(.system(size: 13))
        .frame(maxWidth: .infinity, alignment: .leading)
      // Each control at its own size, right edges on one line, as System Settings lays out its rows.
      control
        .labelsHidden()
        .fixedSize()
    }
    .padding(.horizontal, 14)
    .frame(height: 36)
  }
}

#if DEBUG
  /// Where the settings window's parts are, for SettingsCheck (window coordinates, top-left origin).
  @MainActor
  enum SettingsProbe {
    static var section: SettingsSection?
    static var title: CGRect?
    static var firstItem: CGRect?
    static var list: CGRect?
    static var listFocused = false
    /// Sessions the menu's 关闭会话 closed (SettingsCheck: ⌘W in settings closes none).
    static var closedSessions = 0
  }
#endif

/// The settings window's own fills (Figma 141A): its content is lighter than the main window's in dark (#2B2B2B, the
/// panel #131313 and the groups #2F2F2F on it), white in light with #FAFAFA groups. Fixed components: the system's fills
/// came out within two levels of the content in dark (#1E on #1E / #20), so the panel, the selected row and the groups
/// did not read apart.
enum SettingsColors {
  static let content = NSColor.dynamic(
    light: .white, dark: NSColor(srgbRed: 0x2B / 255, green: 0x2B / 255, blue: 0x2B / 255, alpha: 1))
  static let group = NSColor.dynamic(
    light: NSColor(srgbRed: 0xFA / 255, green: 0xFA / 255, blue: 0xFA / 255, alpha: 1),
    dark: NSColor(srgbRed: 0x2F / 255, green: 0x2F / 255, blue: 0x2F / 255, alpha: 1))
}

/// A settings pop-up at the kit's fixed width (Figma 139D: 180 × 24, regular size): the system pop-up button, as a
/// SwiftUI menu Picker sizes itself to its widest item whatever frame it is given. `label` is its row's, for VoiceOver;
/// a stored value no option has (an older setting, a model the agent no longer lists) shows as `title(value)`.
struct SettingsMenu<Value: Hashable>: View {
  let id: String
  let label: LocalizedStringResource
  let options: [(value: Value, title: String)]
  @Binding var selection: Value
  /// nil: as wide as the longest option.
  var width: CGFloat? = 180
  var title: (Value) -> String = { String(describing: $0) }

  var body: some View {
    let index = options.firstIndex { $0.value == selection }
    PopUpChoice(
      identifier: "settings.\(id)",
      entries: options.indices.map { .item(id: String($0), title: options[$0].title) },
      selection: index.map(String.init), placeholder: index == nil ? title(selection) : nil,
      label: String(ui: label)
    ) { picked in
      if let at = Int(picked), options.indices.contains(at) { selection = options[at].value }
    }
    .frame(width: width)
    .fixedSize(horizontal: width == nil, vertical: false)
  }
}
