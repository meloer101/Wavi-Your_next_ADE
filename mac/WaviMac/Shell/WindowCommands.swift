// The app's menus (Figma 140I–K; the Electron app's src/main/windows.ts menu and SHORTCUTS): the main window publishes
// what it can do now (`WindowCommands`, a focused scene value) and the menus run it, so a command is greyed where it
// does nothing; ⌘K runs the same commands. The split's items are SplitCommands, ⌥⌘Q is QuitCommands, ⌘O is
// OpenProjectCommands. Not here yet: 在新窗口中打开项目… (⇧⌘O) and 把这一格移到新窗口 come with several windows (P6).
import SwiftUI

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
}

extension FocusedValues {
  /// The key window's commands (nil while a sheet or the palette has the keyboard).
  @Entry var windowCommands: WindowCommands?
}

struct WindowMenus: Commands {
  let overlays: Overlays
  @FocusedValue(\.windowCommands) private var commands

  var body: some Commands {
    CommandGroup(replacing: .appSettings) {
      Button("设置…") { overlays.settings = true }
        .keyboardShortcut(",")
        .disabled(blocked)
      Button("额度…") { openSettings(.usage) }
        .keyboardShortcut("u", modifiers: [.command, .shift])
        .disabled(blocked)
      Button("定时任务…") { commands?.schedules() }
        .keyboardShortcut("t", modifiers: [.command, .shift])
        .disabled(commands == nil)
    }
    CommandGroup(replacing: .newItem) {
      Button("新建会话") { overlays.newSession = true }
        .keyboardShortcut("n")
        .disabled(blocked)
      item("新建标签", commands?.newTab).keyboardShortcut("t")
      item("下一个标签", commands?.stepTab.map { step in { step(1) } })
        .keyboardShortcut(.tab, modifiers: .control)
      item("上一个标签", commands?.stepTab.map { step in { step(-1) } })
        .keyboardShortcut(.tab, modifiers: [.control, .shift])
      Divider()
    }
    // ⌘W closes the shown session, not the window (the Electron app's File menu has no window Close either).
    CommandGroup(replacing: .saveItem) {
      Divider()
      item("关闭会话", commands?.closeSession).keyboardShortcut("w")
    }
    CommandGroup(after: .pasteboard) {
      Divider()
      item("在终端中查找…", commands?.find).keyboardShortcut("f")
    }
    CommandMenu("会话") {
      Button("跳转到…") { overlays.palette.toggle() }
        .keyboardShortcut("k")
        .disabled(overlays.sheetOpen)
      item("看板", commands?.toggleBoard).keyboardShortcut("a", modifiers: [.command, .shift])
      item("下一个需要你的会话", commands?.nextAttention).keyboardShortcut("j")
      Divider()
      item("重命名会话", commands?.rename)
      item("Git 下一步", commands?.gitNext).keyboardShortcut("m", modifiers: [.command, .shift])
    }
    CommandGroup(replacing: .sidebar) {
      item("显示 / 隐藏侧栏", commands?.toggleSidebar).keyboardShortcut("s", modifiers: [.command, .control])
      item("显示 / 隐藏右侧栏", commands?.toggleInspector).keyboardShortcut("b", modifiers: [.command, .shift])
    }
    CommandGroup(replacing: .toolbar) {
      Divider()
      item("放大", commands?.zoom.map { zoom in { zoom(.bigger) } }).keyboardShortcut("+")
      item("缩小", commands?.zoom.map { zoom in { zoom(.smaller) } }).keyboardShortcut("-")
      item("实际大小", commands?.zoom.map { zoom in { zoom(.reset) } }).keyboardShortcut("0")
      Divider()
    }
  }

  /// The palette or a sheet over the main window: what would open behind it stays off.
  private var blocked: Bool { overlays.palette || overlays.sheetOpen }

  private func item(_ title: LocalizedStringKey, _ action: (() -> Void)?) -> some View {
    Button(title) { action?() }
      .disabled(action == nil)
  }

  /// 额度… opens settings on its section (the Electron app's `openSettings('usage')`).
  private func openSettings(_ section: SettingsSection) {
    UserDefaults.standard.set(section.rawValue, forKey: SettingsWindow.sectionKey)
    overlays.settings = true
  }
}
