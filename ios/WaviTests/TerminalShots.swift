// A screenshot generator, not an assertion test: a terminal session's page (Figma C‴ `2776:4352`) drawn to PNGs — at rest
// (T1, dark and light), waiting on the user with the key row (T3), without the Mac (T4) and starting. The screen is a
// stand-in's, in the colours and the 51 columns of Figma's. `test-results/terminal/` when the shell names WAVI_SHOT_DIR.
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Wavi

private let now = Date().timeIntervalSince1970 * 1000
private let pairing = Pairing(device: "terminal-shot", secret: WaviCrypto.b64u(Data(repeating: 6, count: 32)),
  macName: "MacBook Pro", urls: ["ws://127.0.0.1:9"])

private func run(_ text: String, _ color: TerminalRun.Color? = nil, _ style: Int? = nil) -> TerminalRun { TerminalRun(t: text, f: color, s: style) }
private let purple = TerminalRun.Color.hex("#6b50ff")

private let lines: [[TerminalRun]] = [
  [run("CRUSH ", purple, 1), run("/////////////////////", purple), run(" auth-fix "), run("• 38% • ctrl+d", nil, 2)],
  [],
  [run("│ ", .ansi(4)), run("refresh "), run("失败以后会话会掉线，帮我查一下原因", nil, 64)],
  [],
  [run("✓ ", .ansi(2)), run("View ", .ansi(4)), run("src/auth/refresh.ts", nil, 2)],
  [run("✓ ", .ansi(2)), run("Edit ", .ansi(4)), run("src/auth/refresh.ts", nil, 2)],
  [run("   12   const res = await fetchToken(s);")],
  [run("   13 - if (!res.ok) throw new Failed(s.id);", .ansi(1))],
  [run("   13 + if (res.ok) return res.token;", .ansi(2))],
  [run("   14 + await sleep(delay);", .ansi(2))],
  [],
  [run("● ", purple), run("Bash ", .ansi(4)), run("npm test -- src/auth", nil, 2)],
]
private let box: [[TerminalRun]] = [
  [],
  [run("╭" + String(repeating: "─", count: 47) + "╮", purple)],
  [run("│", purple), run(" Permission Required" + String(repeating: " ", count: 27)), run("│", purple)],
  [run("│", purple), run(" npm test -- src/auth" + String(repeating: " ", count: 26)), run("│", purple)],
  [run("│", purple), run(" "), TerminalRun(t: " Allow ", f: .ansi(231), b: purple), run("  Allow for Session   Deny" + String(repeating: " ", count: 13)), run("│", purple)],
  [run("╰" + String(repeating: "─", count: 47) + "╯", purple)],
]

@Suite @MainActor struct TerminalShots {
  @Test func everyState() async throws {
    let screens: [(String, SessionStatus, [[TerminalRun]]?, Bool)] = [
      ("rest", .running, lines, true), ("asks", .needsYou, lines + box, true), ("offline", .running, lines, false), ("starting", .idle, nil, true),
    ]
    for (name, status, rows, linked) in screens {
      let cache = PhoneCache(root: FileManager.default.temporaryDirectory.appendingPathComponent("terminal-\(name)", isDirectory: true))
      var session = RemoteSession(id: "s1", projectId: "p1", title: "Cookie 会话迁移", agent: "crush", status: status, action: nil,
        since: now - 20_000, activity: now, branch: "auth-fix", reply: nil, ship: nil, shipNotice: nil)
      session.terminal = true
      cache.saveSessions(RemoteSessionList(projects: [RemoteProject(id: "p1", name: "terminal-reborn")], sessions: [session]),
        heardAt: now, scope: PhoneCache.scope(pairing))
      await cache.flush()
      for (style, theme) in [(UIUserInterfaceStyle.dark, "dark"), (.light, "light")] {
        let model = AppModel(pairing: pairing, cache: cache, connects: false)
        let screen = rows.map { rows in
          TerminalUpdate(session: "s1", start: 0, end: 40, cols: 51, reset: true,
            rows: rows.enumerated().map { .init(at: $0.offset, runs: $0.element) }, cursor: .init(at: 38, col: 2), full: true)
        }
        model.stageForShots(link: linked ? .open(url: "ws://100.101.2.3:7429") : .offline(.unknown), terminal: screen)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = UIHostingController(rootView: NavigationStack { SessionView(id: "s1") }.environment(model))
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(500))
        // Opening the page clears what a session before it showed: staged again on the open page.
        model.stageForShots(link: linked ? .open(url: "ws://100.101.2.3:7429") : .offline(.unknown), terminal: screen)
        try await Task.sleep(for: .milliseconds(400))
        let image = UIGraphicsImageRenderer(size: window.bounds.size).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let folder = ProcessInfo.processInfo.environment["WAVI_SHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
          ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("terminal-\(name)-\(theme).png")
        try image.pngData()?.write(to: path)
        print("SHOT \(name)-\(theme): \(path.path)")
        window.isHidden = true
      }
    }
  }
}
