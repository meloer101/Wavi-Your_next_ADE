// The split's keys in the 显示 menu (PRD F20, src/main/windows.ts's View menu, shortcuts.ts): ⌘D / ⇧⌘D split the pane
// with the keyboard right / down (the new pane picks its session first), ⌃⌘W 关掉这一格 closes it, ⌥⌘ arrows move the
// keyboard to the neighbouring pane, 把这一格移到新窗口 gives its session a window of its own (PRD F20 · 多窗口). ⌘W
// stays 关闭会话. They act on the key window's panes (its focused scene value).
import SwiftUI
import WaviKit

extension FocusedValues {
  /// The key window's panes.
  @Entry var paneLayout: PaneLayout?
}

struct SplitCommands: Commands {
  /// 设置 · 外观 · 界面语言: the menu is built again in the new language when it changes (AppLang).
  @AppStorage(AppLang.key) private var language = AppSettings.Language.system.rawValue
  @FocusedValue(\.paneLayout) private var layout

  /// The key window's panes; during `-WaviSplitCheck`, run in the background with no key window, and `-WaviWalkCheck`
  /// when no focused value reaches the menus, the main window's.
  private var target: PaneLayout? {
    #if DEBUG
      if layout == nil, SplitCheck.running || WalkCheck.menusUnreachable { return SplitCheck.layout }
    #endif
    return layout
  }

  var body: some Commands {
    let _ = language
    CommandGroup(after: .sidebar) {
      Divider()
      Button(String(ui: "向右拆分")) { target?.splitFocused(.right) }
        .keyboardShortcut("d")
      Button(String(ui: "向下拆分")) { target?.splitFocused(.bottom) }
        .keyboardShortcut("d", modifiers: [.command, .shift])
      // ⌃⌘W, not the Electron app's ⌥⌘W: that is the system's 全部关闭 (macOS convention wins, N4 decision).
      Button(String(ui: "关掉这一格")) { target?.closeFocused() }
        .keyboardShortcut("w", modifiers: [.command, .control])
      Button(String(ui: "移到左边的格")) { target?.focusToward(.left) }
        .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
      Button(String(ui: "移到右边的格")) { target?.focusToward(.right) }
        .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
      Button(String(ui: "移到上面的格")) { target?.focusToward(.up) }
        .keyboardShortcut(.upArrow, modifiers: [.command, .option])
      Button(String(ui: "移到下面的格")) { target?.focusToward(.down) }
        .keyboardShortcut(.downArrow, modifiers: [.command, .option])
      Button(String(ui: "把这一格移到新窗口")) { target?.moveFocusedToNewWindow(from: NSApp.keyWindow?.frame) }
        .disabled(target?.active() == nil || target?.canMoveOut() != true)
    }
  }
}
