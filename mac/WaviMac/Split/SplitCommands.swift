// The split's keys in the 显示 menu (PRD F20, src/main/windows.ts's View menu, shortcuts.ts): ⌘D / ⇧⌘D split the pane
// with the keyboard right / down (the new pane picks its session first), ⌥⌘W closes it, ⌥⌘ arrows move the keyboard
// to the neighbouring pane. ⌘W stays 关闭会话. They act on the key window's panes (its focused scene value).
import SwiftUI
import WaviKit

extension FocusedValues {
  /// The key window's panes.
  @Entry var paneLayout: PaneLayout?
}

struct SplitCommands: Commands {
  @FocusedValue(\.paneLayout) private var layout

  var body: some Commands {
    CommandGroup(after: .sidebar) {
      Divider()
      Button("向右拆分") { layout?.splitFocused(.right) }
        .keyboardShortcut("d")
      Button("向下拆分") { layout?.splitFocused(.bottom) }
        .keyboardShortcut("d", modifiers: [.command, .shift])
      Button("关掉这一格") { layout?.closeFocused() }
        .keyboardShortcut("w", modifiers: [.command, .option])
      Button("移到左边的格") { layout?.focusToward(.left) }
        .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
      Button("移到右边的格") { layout?.focusToward(.right) }
        .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
      Button("移到上面的格") { layout?.focusToward(.up) }
        .keyboardShortcut(.upArrow, modifiers: [.command, .option])
      Button("移到下面的格") { layout?.focusToward(.down) }
        .keyboardShortcut(.downArrow, modifiers: [.command, .option])
    }
  }
}
