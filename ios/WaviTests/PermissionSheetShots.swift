// The permission sheet (PRD F22 v1.372, Figma C8 `2644:1219`, C9 `2644:1321`): asking, and after 拒绝 with the field for why,
// dark and light. Presented as SwiftUI presents it (the system's sheet), drawn to `permission-sheet-*.png` in the simulator's
// temporary folder, the paths in the test log.
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Wavi

private struct Harness: View {
  let denying: Bool
  @State private var shown = true

  var body: some View {
    let prompt = RemotePrompt(kind: "permission", id: "s1:p1", sessionId: "s1", createdAt: Date().timeIntervalSince1970 * 1000 - 48_000,
      answerable: true, tool: "Bash", input: ["command": .string("npm test -- src/auth"), "description": .string("跑 auth 目录的测试，看重试逻辑有没有改对")],
      canAllowAlways: true, allowAlways: AllowAlwaysScope(scope: "project", rules: [PermissionRule(tool: "Bash", content: "npm test:*")]))
    Color.bgApp.ignoresSafeArea()
      .sheet(isPresented: $shown) { PermissionAsk(prompt: prompt, error: .constant(nil), close: {}, denying: denying) }
  }
}

@MainActor
private func shot(denying: Bool, _ style: UIUserInterfaceStyle, named name: String) async throws {
  let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
  window.windowScene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
  window.overrideUserInterfaceStyle = style
  let host = UIHostingController(rootView: Harness(denying: denying).environment(AppModel(pairing: nil, connects: false)))
  host.view.backgroundColor = .clear
  window.rootViewController = host
  window.makeKeyAndVisible()
  try await Task.sleep(for: .milliseconds(700))
  guard let sheet = host.presentedViewController else {
    Issue.record("\(name): the sheet did not present")
    return
  }
  sheet.view.layoutIfNeeded()
  let image = UIGraphicsImageRenderer(size: window.bounds.size).image { window.layer.render(in: $0.cgContext) }
  let path = FileManager.default.temporaryDirectory.appendingPathComponent("permission-sheet-\(name).png")
  try image.pngData()?.write(to: path)
  print("SHOT \(name): \(path.path) 402x874")
  window.isHidden = true
}

@Suite @MainActor struct PermissionSheetShots {
  @Test func askingAndDenying() async throws {
    for (style, name) in [(UIUserInterfaceStyle.dark, "dark"), (.light, "light")] {
      try await shot(denying: false, style, named: "ask-\(name)")
      try await shot(denying: true, style, named: "deny-\(name)")
    }
  }
}
