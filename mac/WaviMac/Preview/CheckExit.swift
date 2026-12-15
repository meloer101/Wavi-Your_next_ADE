// Debug builds only: how a `-Wavi…Check` launch quits. The pty daemon keeps its sessions when the app quits (the
// product's rule), so a check that quit with `exit` left its profile's daemon and every shell it started running, one
// set per run. `quit` ends them first (`Terminals.endAll`, the 退出并结束所有会话 path, at most 2 s), then exits.
// Checks run twice on one profile (the first run leaves sessions for the second to take in: Split, Hook, Gui, Model,
// TerminalPanel) keep calling `exit` and shut the daemon down themselves.
#if DEBUG
  import Foundation
  import WaviKit

  @MainActor
  enum CheckExit {
    /// The app's terminals, set once at launch.
    static weak var terminals: Terminals?

    static func quit(_ code: Int32) async -> Never {
      await terminals?.endAll()
      exit(code)
    }

    /// Runs a check whose expected text is its Figma frames' Chinese in 中文 (设置 · 外观 · 界面语言), whatever the Mac's
    /// language, and puts the setting back after.
    static func inChinese<T>(_ body: () async -> T) async -> T {
      let defaults = UserDefaults.standard
      let saved = defaults.object(forKey: AppLang.key)
      defaults.set("zh", forKey: AppLang.key)
      for _ in 0..<30 where AppLang.lang != .zh { try? await Task.sleep(for: .milliseconds(100)) }
      let result = await body()
      defaults.set(saved, forKey: AppLang.key)
      return result
    }
  }
#endif
