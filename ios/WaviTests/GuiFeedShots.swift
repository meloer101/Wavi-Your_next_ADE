// A screenshot generator, not an assertion test: a GUI session of any agent on the session page (PRD F22, design
// docs/prd/2026-12-22-design-phone-every-agent.md), drawn to PNGs, dark and light: its agent starting, a reply as it is
// written with a message queued behind it, and an agent that could not start. `test-results/gui-feed/` when the shell
// names WAVI_SHOT_DIR, the simulator's temporary folder otherwise.
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Wavi

private let now = Date().timeIntervalSince1970 * 1000
private let pairing = Pairing(device: "gui-feed-shot", secret: WaviCrypto.b64u(Data(repeating: 5, count: 32)),
  macName: "MacBook Pro", urls: ["ws://127.0.0.1:9"])

private let talk = [
  ChatItem(kind: "user", id: "u", at: now - 20_000, text: "续期逻辑在哪？"),
  ChatItem(kind: "tool", id: "a", at: now - 15_000, name: "Read", arg: "src/auth/session.ts", state: "ok"),
  ChatItem(kind: "tool", id: "b", at: now - 12_000, name: "Grep", arg: "refreshToken", state: "ok"),
]

@Suite @MainActor struct GuiFeedShots {
  @Test func everyState() async throws {
    let screens: [(String, SessionStatus, FeedUpdate)] = [
      ("starting", .idle, FeedUpdate(session: "s1", items: [], start: 0, reset: true, starting: true)),
      ("writing", .running, FeedUpdate(session: "s1", items: talk, start: 0, reset: true,
        live: .init(kind: "text", text: "续期在 `src/auth/session.ts`：收到 401 后才刷新，所以过期后的第一个请求"),
        queued: [.init(id: "q1", text: "顺便看看请求层")])),
      ("failed", .error, FeedUpdate(session: "s1", items: talk, start: 0, reset: true, failure: "没能启动 dsh：命令不存在")),
    ]
    for (name, status, feed) in screens {
      let cache = PhoneCache(root: FileManager.default.temporaryDirectory.appendingPathComponent("gui-feed-\(name)", isDirectory: true))
      let session = RemoteSession(id: "s1", projectId: "p1", title: "会话续期", agent: "dsh", status: status, action: nil,
        since: now - 20_000, activity: now, branch: "main", reply: nil, ship: nil, shipNotice: nil)
      cache.saveSessions(RemoteSessionList(projects: [RemoteProject(id: "p1", name: "terminal-reborn")], sessions: [session]),
        heardAt: now, scope: PhoneCache.scope(pairing))
      await cache.flush()
      for (style, theme) in [(UIUserInterfaceStyle.dark, "dark"), (.light, "light")] {
        let model = AppModel(pairing: pairing, cache: cache, connects: false)
        model.stageForShots(link: .open(url: "ws://100.101.2.3:7429"), feed: feed)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = UIHostingController(rootView: NavigationStack { SessionView(id: "s1") }.environment(model))
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(600))
        let image = UIGraphicsImageRenderer(size: window.bounds.size).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let folder = ProcessInfo.processInfo.environment["WAVI_SHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
          ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("gui-feed-\(name)-\(theme).png")
        try image.pngData()?.write(to: path)
        print("SHOT \(name)-\(theme): \(path.path)")
        window.isHidden = true
      }
    }
  }
}
