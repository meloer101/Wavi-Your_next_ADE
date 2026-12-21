// The app's menus (Figma 140I–K; the Electron app's src/main/windows.ts menu and SHORTCUTS): the main window publishes
// what it can do now (`WindowCommands`, a focused scene value) and the menus run it, so a command is greyed where it
// does nothing; ⌘K runs the same commands. The split's items (把这一格移到新窗口 among them) are SplitCommands, ⌥⌘Q is
// QuitCommands, ⌘O and under it 在新窗口中打开项目… (⇧⌘O, PRD F20 · 多窗口) are OpenProjectCommands. Each window publishes
// its own commands, so they act in the window with the keyboard.
import SwiftUI
import WaviKit

/// What the main window can do from the menus and ⌘K; a nil command is greyed.
struct WindowCommands {
  /// ⌘T: a new tab of the shown session's agent in its worktree.
  var newTab: (() -> Void)?
  /// ⌃Tab / ⌃⇧Tab: the next (1) or previous (-1) tab.
  var stepTab: ((Int) -> Void)?
  /// ⌘W: the shown session, with its confirmation when it interrupts an agent.
  var closeSession: (() -> Void)?
  /// ⌘F: the find bar over the shown session's terminal.
  var find: (() -> Void)?
  /// ⇧⌘A: the board, or back to the session.
  var toggleBoard: () -> Void
  /// ⌘J: the next session that needs the user.
  var nextAttention: (() -> Void)?
  /// 重命名会话: the shown session's tab becomes a field.
  var rename: (() -> Void)?
  /// ⇧⌘M: the git button's step.
  var gitNext: (() -> Void)?
  /// ⌃⌘S.
  var toggleSidebar: () -> Void
  /// ⇧⌘B: the right panel on its last view, or closed.
  var toggleInspector: (() -> Void)?
  /// ⌘+ / ⌘- / ⌘0 on the terminal the keyboard is in.
  var zoom: ((TerminalZoom.Step) -> Void)?
  /// ⇧⌘T.
  var schedules: () -> Void
  /// 移到新窗口 (the toolbar's …): the shown session in a window of its own.
  var moveToNewWindow: (() -> Void)?
  /// ⇧⌘O: the folder panel, then that project in its own window.
  var openProjectInWindow: (() -> Void)?
  /// ⌥⌘P: pin or unpin the selected sidebar row (PRD v1.378).
  var pinSelected: (() -> Void)? = nil
  /// The selected row is pinned: the menu item reads 取消置顶.
  var pinnedSelected = false
}

extension FocusedValues {
  /// The key window's commands (nil while a sheet or the palette has the keyboard).
  @Entry var windowCommands: WindowCommands?
}

struct WindowMenus: Commands {
  /// 设置 · 外观 · 界面语言: the menu is built again in the new language when it changes (AppLang).
  @AppStorage(AppLang.key) private var language = AppSettings.Language.system.rawValue
  let overlays: Overlays
  @FocusedValue(\.windowCommands) private var commands

  var body: some Commands {
    let _ = language
    CommandGroup(replacing: .appSettings) {
      Button(String(ui: "设置…")) { overlays.settings = true }
        .keyboardShortcut(",")
        .disabled(blocked)
      Button(String(ui: "额度…")) { openSettings(.usage) }
        .keyboardShortcut("u", modifiers: [.command, .shift])
        .disabled(blocked)
      Button(String(ui: "定时任务…")) { commands?.schedules() }
        .keyboardShortcut("t", modifiers: [.command, .shift])
        .disabled(commands == nil)
    }
    CommandGroup(replacing: .newItem) {
      Button(String(ui: "新建会话")) { overlays.newSession = true }
        .keyboardShortcut("n")
        .disabled(blocked)
      item(String(ui: "新建标签"), commands?.newTab).keyboardShortcut("t")
      item(String(ui: "下一个标签"), commands?.stepTab.map { step in { step(1) } })
        .keyboardShortcut(.tab, modifiers: .control)
      item(String(ui: "上一个标签"), commands?.stepTab.map { step in { step(-1) } })
        .keyboardShortcut(.tab, modifiers: [.control, .shift])
    }
    // ⌘W closes the shown session, not the window (the Electron app's File menu has no window Close either).
    CommandGroup(replacing: .saveItem) {
      Divider()
      item(String(ui: "关闭会话"), closeSession).keyboardShortcut("w")
    }
    CommandGroup(after: .pasteboard) {
      Divider()
      item(String(ui: "在终端中查找…"), commands?.find).keyboardShortcut("f")
    }
    CommandMenu(String(ui: "会话")) {
      Button(String(ui: "跳转到…")) { overlays.palette.toggle() }
        .keyboardShortcut("k")
        .disabled(overlays.sheetOpen)
      item(String(ui: "看板"), commands?.toggleBoard).keyboardShortcut("a", modifiers: [.command, .shift])
      item(String(ui: "下一个需要你的会话"), commands?.nextAttention).keyboardShortcut("j")
      Divider()
      item(String(ui: "重命名会话"), commands?.rename)
      item(
        commands?.pinnedSelected == true ? String(ui: "取消置顶") : String(ui: "置顶"), commands?.pinSelected
      )
      .keyboardShortcut("p", modifiers: [.option, .command])
      item(String(ui: "Git 下一步"), commands?.gitNext).keyboardShortcut("m", modifiers: [.command, .shift])
    }
    CommandGroup(replacing: .sidebar) {
      item(String(ui: "显示 / 隐藏侧栏"), commands?.toggleSidebar).keyboardShortcut("s", modifiers: [.command, .control])
      item(String(ui: "显示 / 隐藏右侧栏"), commands?.toggleInspector).keyboardShortcut("b", modifiers: [.command, .shift])
    }
    CommandGroup(replacing: .toolbar) {
      Divider()
      item(String(ui: "放大"), commands?.zoom.map { zoom in { zoom(.bigger) } }).keyboardShortcut("+")
      item(String(ui: "缩小"), commands?.zoom.map { zoom in { zoom(.smaller) } }).keyboardShortcut("-")
      item(String(ui: "实际大小"), commands?.zoom.map { zoom in { zoom(.reset) } }).keyboardShortcut("0")
      Divider()
    }
  }

  private var closeSession: (() -> Void)? {
    #if DEBUG
      commands?.closeSession.map { close in
        {
          SettingsProbe.closedSessions += 1
          close()
        }
      }
    #else
      commands?.closeSession
    #endif
  }

  /// The palette or a sheet over the main window: what would open behind it stays off.
  private var blocked: Bool { overlays.palette || overlays.sheetOpen }

  private func item(_ title: String, _ action: (() -> Void)?) -> some View {
    Button(title) { action?() }
      .disabled(action == nil)
  }

  /// 额度… opens settings on its section (the Electron app's `openSettings('usage')`).
  private func openSettings(_ section: SettingsSection) {
    UserDefaults.standard.set(section.rawValue, forKey: SettingsWindow.sectionKey)
    overlays.settings = true
  }
}
