// 设置 · 快捷键 (Figma 139G; src/renderer/settings/ShortcutsPane.tsx): every shortcut, grouped by where it works; the
// action on the left, the keys on the right. Read-only (no rebinding): elsewhere the hints show only on hover (PRD
// v1.210), so this page is where they are all seen. The table is WaviKit's ShortcutList (the Electron app's), as the
// native app binds it (`groups`): its own keys where they differ, without the ones it does not bind yet.
import SwiftUI
import WaviKit

struct ShortcutsPane: View {
  /// The native app's keys where they are not the Electron app's: ⌃⌘S hides the sidebar (⌘B is the system's bold in
  /// text), ⌃⌘W closes a pane (⌥⌘W is the system's 全部关闭).
  static let nativeKeys: [String: [String]] = [
    "toggle-sidebar": ["Ctrl+CmdOrCtrl+S"],
    "close-pane": ["Ctrl+CmdOrCtrl+W"],
  ]

  /// Rows whose keys the native app does not bind yet, with the unit that brings them (docs/ROADMAP.md N4): several
  /// windows (P6), the terminal's line and word keys and pasted files (P8), the browser's keys (P10), multi-select
  /// clicks in the sidebar (P5), 插入路径到终端 (P8).
  static let unbound: Set<String> = [
    "open-project-in-window", "delete-line", "line-ends", "word", "paste-file", "address", "reload", "history",
    "annotate", "port-outside", "file-insert", "multi-pick",
  ]

  /// What the page lists.
  static var groups: [ShortcutList.Group] {
    ShortcutList.groups.compactMap { group in
      let rows = group.rows.filter { !unbound.contains($0.id) }.map { row in
        nativeKeys[row.id].map { ShortcutList.Row(row.id, $0, range: row.range) } ?? row
      }
      return rows.isEmpty ? nil : ShortcutList.Group(id: group.id, rows: rows)
    }
  }

  var body: some View {
    SettingsPane(title: "快捷键") {
      ForEach(Self.groups, id: \.id) { group in
        SettingsGroup(title: Self.groupTitle(group.id)) {
          ForEach(group.rows, id: \.id) { row in
            HStack(spacing: 12) {
              Text(Self.rowTitle(row.id))
                .font(.system(size: 13))
                .frame(maxWidth: .infinity, alignment: .leading)
              Text(verbatim: Self.keys(row))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .accessibilityElement(children: .combine)
            #if DEBUG
              .onAppear { SettingsPanesProbe.shortcutKeys[row.id] = Self.keys(row) }
            #endif
          }
        }
      }
    }
  }

  /// The keys as drawn: alternatives apart, the ends of a range joined by an en dash.
  static func keys(_ row: ShortcutList.Row) -> String {
    let click = String(localized: "点击")
    let space = String(localized: "空格")
    return row.keys.map { ShortcutList.keyText($0, click: click, space: space) }
      .joined(separator: row.range ? " – " : "   ")
  }

  static func groupTitle(_ id: String) -> LocalizedStringKey {
    switch id {
    case "sessions": "会话"
    case "window": "窗口与面板"
    case "split": "分屏"
    case "terminal": "终端"
    case "browser": "浏览器"
    case "files": "文件"
    default: "面板、看板与对话"
    }
  }

  // One case per row of ShortcutList.groups; ShortcutListTests holds the ids to the TS table.
  static func rowTitle(_ id: String) -> LocalizedStringKey {
    switch id {
    case "new-session": "新建会话"
    case "close-session": "关闭会话"
    case "new-tab": "在这个 worktree 新开标签"
    case "switch-tab": "下一个 / 上一个标签"
    case "command-palette": "跳转到…"
    case "nth": "切换到第 1–9 个会话"
    case "next-attention": "下一个等你处理的会话"
    case "toggle-overview": "看板"
    case "find": "在终端里查找"
    case "merge-worktree": "会话头 git 按钮的下一步（提交、推送、创建 PR…）"
    case "quit-all": "退出并结束所有会话"
    case "open-project": "打开项目…"
    case "open-project-in-window": "在新窗口打开项目…"
    case "toggle-sidebar": "收起 / 展开侧栏"
    case "toggle-right-panel": "收起 / 展开右侧栏"
    case "settings": "设置"
    case "open-usage": "额度"
    case "open-schedules": "定时任务"
    case "font-size": "终端字号放大 / 缩小 / 还原"
    case "fullscreen": "全屏"
    case "split-right": "向右分屏"
    case "split-down": "向下分屏"
    case "close-pane": "关闭这一格"
    case "focus-pane": "移到左 / 右 / 上 / 下一格"
    case "delete-line": "删到行首"
    case "line-ends": "到行首 / 行尾"
    case "word": "按词移动"
    case "find-steps": "查找：上一个 / 下一个 / 关闭"
    case "open-link": "链接用系统浏览器或默认编辑器打开"
    case "paste-file": "粘贴截图或文件"
    case "address": "地址栏"
    case "reload": "刷新 / 强制刷新"
    case "history": "后退 / 前进"
    case "annotate": "标注页面"
    case "port-outside": "端口用系统浏览器打开"
    case "file-preview": "预览"
    case "file-open": "用默认编辑器打开"
    case "file-reveal": "在 Finder 中显示"
    case "file-insert": "把路径插入终端"
    case "file-copy": "复制相对路径"
    case "sheet-confirm": "面板的主按钮（合并、归档、创建…）"
    case "sheet-cancel": "取消 / 关闭面板"
    case "chat": "对话：发送 / 换行 / 停止"
    case "board": "看板：筛选 / 预览 / 进入会话"
    default: "侧栏、看板多选"
    }
  }
}
