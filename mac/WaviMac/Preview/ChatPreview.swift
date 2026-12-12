// 138A's conversation (Screens 2, section 138), until the GUI drivers feed the chat. Session content, not interface
// text, so it stays as written.
import Foundation

extension ChatSession {
  static func preview() -> [String: ChatSession] {
    ["cookie": cookie()]
  }

  private static func cookie() -> ChatSession {
    ChatSession(
      items: [
        .text(id: "t1", text: AgentText("我先看一下现在的登录和会话是怎么存 token 的。")),
        .tool(ToolItemState(id: "r1", name: "Read", arg: "server/auth/session.ts", state: .ok)),
        .tool(ToolItemState(id: "g1", name: "Grep", arg: "localStorage", state: .ok)),
        .tool(ToolItemState(id: "r2", name: "Read", arg: "server/auth/login.ts", state: .ok)),
        .tool(ToolItemState(id: "r3", name: "Read", arg: "server/auth/refresh.ts", state: .ok)),
        .tool(ToolItemState(id: "g2", name: "Grep", arg: "setItem\\('token'", state: .ok)),
        .tool(ToolItemState(id: "r4", name: "Read", arg: "client/src/api.ts", state: .ok)),
        .tool(ToolItemState(id: "r5", name: "Read", arg: "client/src/session.ts", state: .ok)),
        .tool(ToolItemState(id: "g3", name: "Grep", arg: "Set-Cookie", state: .ok)),
        .tool(ToolItemState(id: "r6", name: "Read", arg: "server/middleware/auth.ts", state: .ok)),
        .user(
          UserItemState(
            id: "u1", text: "刷新接口也改成读 cookie，改完跑一遍 auth 的测试",
            files: ["~/Downloads/auth-spec.pdf", "~/Downloads/safari-cookie.har"], at: clock(14, 20))),
        .text(id: "t2", text: AgentText("刷新接口在 server/auth/refresh.ts，先改它：")),
        .tool(ToolItemState(id: "r7", name: "Read", arg: "server/auth/session.ts", state: .ok)),
        .tool(
          ToolItemState(
            id: "e1", name: "Edit", arg: "server/auth/refresh.ts", state: .ok,
            diff: FileDiffState(
              path: "server/auth/refresh.ts",
              lines: [
                "   const token = sign(user.id)",
                "-  return { token }",
                "+  res.cookie('session', token, {",
                "+    httpOnly: true, secure: true, sameSite: 'lax' })",
                "+  return { ok: true }",
              ],
              added: 3, removed: 1))),
        .tool(ToolItemState(id: "b1", name: "Bash", arg: "pnpm vitest run server/auth", state: .running)),
        .tool(
          ToolItemState(
            id: "w1", name: "TodoWrite", arg: "", state: .ok,
            todos: [
              TodoState(text: "登录接口改成 Set-Cookie", status: .completed),
              TodoState(text: "删掉 session.ts 里的 localStorage", status: .completed),
              TodoState(text: "跑 auth 测试并修失败的用例", status: .inProgress),
              TodoState(text: "确认 Safari 的 SameSite 行为", status: .pending),
            ])),
      ],
      busy: true, picks: claudePicks, models: claudeModels, efforts: claudeEfforts, contextUsed: 0.3)
  }

  /// Today at `hour`:`minute`, as epoch ms.
  static func clock(_ hour: Int, _ minute: Int) -> Double {
    let day = Calendar.current.startOfDay(for: Date())
    return (day.timeIntervalSince1970 + Double(hour * 3600 + minute * 60)) * 1000
  }

  /// A session the preview has no conversation for: empty, idle, with the agent's usual picks.
  static func empty() -> ChatSession {
    ChatSession(
      items: [], busy: false, picks: claudePicks, models: claudeModels, efforts: claudeEfforts, contextUsed: 0)
  }

  private static let claudePicks = PicksState(model: "opus", effort: "high", mode: .auto)
  private static let claudeModels = [
    PickOption(value: "opus", label: "Opus 5.5"), PickOption(value: "sonnet", label: "Sonnet 5.5"),
    PickOption(value: "haiku", label: "Haiku 5.5"),
  ]
  private static let claudeEfforts = ["low", "medium", "high", "xhigh", "max"]
}
