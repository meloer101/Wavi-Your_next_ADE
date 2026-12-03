// A screenshot generator, not an assertion test: it only writes PNGs to be looked at.
// The session page's thinking and tool rows, drawn to PNGs, dark and light (PRD v1.264 ⑥, Figma 122′): a running turn,
// summaries opened with thinking inside, a failed run and a finished turn's 「工作了」 box. The words come from the
// fixture table. `test-results/step-rows/` when the shell names WAVI_SHOT_DIR, the simulator's temporary folder
// otherwise.
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Wavi

@MainActor
private func shot<V: View>(_ view: V, _ style: UIUserInterfaceStyle, named name: String) async throws {
  guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
    Issue.record("\(name): no window scene to draw in")
    return
  }
  let window = UIWindow(windowScene: scene)
  window.frame = CGRect(x: 0, y: 0, width: 402, height: 640)
  window.overrideUserInterfaceStyle = style
  let host = UIHostingController(rootView: view)
  window.rootViewController = host
  window.makeKeyAndVisible()
  try await Task.sleep(for: .milliseconds(500))
  host.view.layoutIfNeeded()
  let image = UIGraphicsImageRenderer(size: window.bounds.size).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
  let folder = ProcessInfo.processInfo.environment["WAVI_SHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    ?? FileManager.default.temporaryDirectory
  try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let path = folder.appendingPathComponent("step-rows-\(name).png")
  try image.pngData()?.write(to: path)
  print("SHOT \(name): \(path.path)")
  window.isHidden = true
}

private func call(_ id: String, _ name: String, _ arg: String, state: String = "ok", added: Int = 0, removed: Int = 0) -> ChatItem {
  let diff = added + removed > 0 ? ToolDiff(path: arg, hunks: [], added: added, removed: removed, truncated: false) : nil
  return ChatItem(kind: "tool", id: id, at: now - 30_000, name: name, arg: arg, state: state, diff: diff)
}
private func said(_ id: String, _ text: String, at: Double? = nil) -> ChatItem { ChatItem(kind: "text", id: id, at: at ?? now - 40_000, text: text) }
private func thought(_ id: String, _ ms: Double) -> ChatItem {
  ChatItem(kind: "thinking", id: id, at: now - 70_000, text: "The refresh logic lives in SessionStore; it only refreshes after a 401, so the first request after expiry always fails once.", ms: ms)
}
private let now = Date().timeIntervalSince1970 * 1000
private let ask = ChatItem(kind: "user", id: "u", at: now - 75_000, text: "三种续期方案各有什么取舍？列个表给我。")

private let start = [ask, thought("k", 4000), said("t1", "先看现在的续期逻辑在哪。"), call("a", "Read", "src/auth/session.ts"), call("b", "Grep", "refreshToken")]

private let running = start + [said("t2", "改 session.ts，到期前 5 分钟续期。"), call("c", "Edit", "session.ts", added: 24, removed: 3),
  call("d", "Bash", "xcodebuild test", state: "running")]

private let opened = [ask, thought("k", 65_000), said("t1", "先看现在的续期逻辑在哪。"), thought("m", 3000), call("z", "Read", "playwright.config.ts"),
  said("t0", "再看请求层。"), thought("l", 2000), call("a", "Read", "src/auth/session.ts"),
  call("b", "Grep", "refreshToken"), call("c", "Read", "src/net/client.ts"), said("t2", "只看失败的那一条："),
  call("d", "Bash", "xcodebuild test -only Refresh")]

private let failed = [ask, said("t1", "改 session.ts，再跑一遍测试。"), call("c", "Edit", "session.ts", added: 24, removed: 3),
  call("d", "Bash", "xcodebuild test", state: "error"), call("e", "Bash", "xcodebuild test -only Refresh"), said("t2", "只看失败的那一条："),
  call("f", "Bash", "xcodebuild test -only Refresh -destination 'platform=iOS Simulator,name=iPhone 17 Pro'", state: "error")]

/// Long words wrap; › follows the last one.
private let long = [ask, call("a", "Edit", "src/auth/session.ts", added: 124, removed: 33), call("b", "Read", "src/net/client.ts"),
  call("c", "Grep", "refreshToken"), call("d", "Skill", "mattpocock-skills:diagnosing-bugs", state: "error"),
  call("e", "Bash", "xcodebuild test -scheme Wavi -destination 'platform=iOS Simulator,name=iPhone 17 Pro'", state: "running"),
  said("t", "只看失败的那一条："),
  call("f", "Bash", "xcodebuild test -only Refresh -destination 'platform=iOS Simulator,name=iPhone 17 Pro'", state: "error")]

private let finished = start + [said("t2", "改 session.ts，到期前 5 分钟续期。"), call("c", "Edit", "session.ts", added: 24, removed: 3),
  call("d", "Bash", "xcodebuild test"), said("t", "改好了：`src/session.ts` 到期前 5 分钟续期，失败三次退回登录页。", at: now)]

@Suite @MainActor struct StepRowShots {
  @Test func theRows() async throws {
    // name, items, turn open, summaries open, fold open, the call the run row names
    let screens: [(String, [ChatItem], Bool, Bool, Bool, String?)] = [
      ("running", running, true, false, false, nil), ("running-in-run-row", running, true, false, false, "d"),
      ("opened", opened, true, true, false, nil), ("failed", failed, true, false, false, nil),
      ("failed-opened", failed, true, true, false, nil), ("worked", finished, false, false, true, nil),
      ("long", long, true, false, false, nil), ("long-opened", long, true, true, false, nil)
    ]
    for (label, items, turnOpen, stepsOpen, foldOpen, runCall) in screens {
      let blocks = transcriptBlocks(items, receipts: [], turnOpen: turnOpen)
      let feed = NavigationStack {
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
              BlockRow(block: block, session: "s1", agent: index == 1 ? "claude" : nil, foldOpen: foldOpen, stepsOpen: stepsOpen, runCall: runCall)
            }
          }
          .padding(.horizontal, Metric.margin)
          .padding(.vertical, 8)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.bgApp)
      }
      .environment(AppModel())
      .environment(\.fileSession, "s1")
      .environment(\.toolText, zhWords)
      for (style, name) in [(UIUserInterfaceStyle.dark, "dark"), (.light, "light")] {
        try await shot(feed, style, named: "\(label)-\(name)")
      }
    }
  }
}
