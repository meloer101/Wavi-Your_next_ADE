// Quitting (src/main/quit.ts, src/shared/lifecycle.ts; PRD §6.8, N4 P2). ⌘Q asks nothing: every session goes on in
// the pty daemon and the next launch attaches to it. 退出并结束所有会话… (⌥⌘Q, Figma 140C / 140D) asks while sessions
// run or wait for the user, then has the daemon write their screens to disk and end them, and itself. A logout, restart
// or shutdown tells the daemon first (Electron's powerMonitor `shutdown` → `system-shutdown`), so the SIGTERM that
// follows ends its sessions instead of keeping them for an app that will not come back.
import AppKit
import SwiftUI
import WaviKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  /// The app's terminals and workspace, handed over by WaviMacApp's init.
  var terminals: Terminals?
  var store: WorkspaceStore?
  /// The windows: ⌘Q keeps the secondary ones for the next launch (AppWindows.quit).
  var windows: AppWindows?
  /// ⌥⌘Q was confirmed: the quit ends the sessions.
  private var endingSessions = false

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.terminals?.systemShutdown() }
    }
  }

  /// 退出并结束所有会话…: asked only while something runs or waits (`endSessionsQuitConfirmation`).
  func quitEndingSessions() async {
    let active = store?.activeSessionCount() ?? 0
    if active > 0 {
      let alert = NSAlert()
      alert.messageText = String(ui: "退出并结束所有会话？")
      alert.informativeText = String(ui: "有 \(active) 个会话正在运行或等你处理，结束后它们会中断。")
      alert.addButton(withTitle: String(ui: "结束并退出"))
      alert.addButton(withTitle: String(ui: "取消"))
      let response: NSApplication.ModalResponse
      if let window = NSApp.mainWindow ?? NSApp.keyWindow {
        response = await alert.beginSheetModal(for: window)
      } else {
        response = alert.runModal()
      }
      guard response == .alertFirstButtonReturn else { return }
    }
    endingSessions = true
    NSApp.terminate(nil)
  }

  /// ⌘Q: the connection is closed as the app goes; the daemon keeps every session, detached, and writes their screens.
  func applicationWillTerminate(_ notification: Notification) {
    terminals?.disconnect()
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    // Both answers below go on to quit: windows closing from here on are not forgotten.
    windows?.quit()
    guard endingSessions, let terminals else { return .terminateNow }
    Task { @MainActor in
      await terminals.endAll()
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }
}

/// 退出并结束所有会话… under 退出 Wavi in the app menu (Figma 140C).
struct QuitCommands: Commands {
  /// 设置 · 外观 · 界面语言: the menu is built again in the new language when it changes (AppLang).
  @AppStorage(AppLang.key) private var language = AppSettings.Language.system.rawValue
  let delegate: AppDelegate

  var body: some Commands {
    let _ = language
    CommandGroup(after: .appTermination) {
      Button(String(ui: "退出并结束所有会话…")) {
        Task { await delegate.quitEndingSessions() }
      }
      .keyboardShortcut("q", modifiers: [.command, .option])
    }
  }
}
