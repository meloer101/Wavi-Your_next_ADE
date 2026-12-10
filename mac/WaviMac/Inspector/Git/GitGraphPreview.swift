// The Git 图谱's drawn data for `-WaviPreview` (Figma 138H): two worktree branches off main, then main's history.
import Foundation
import WaviKit

enum GitGraphPreview {
  static let data: GraphData = {
    let now = Int(Date().timeIntervalSince1970)
    let minute = 60
    let hour = 3600
    let day = 86_400
    // hash, parents, age in seconds, subject.
    let drawn: [(String, [String], Int, String)] = [
      ("c01", ["c02"], 2 * minute, "改 refresh 读 cookie"),
      ("c02", ["c04"], 18 * minute, "session 改用 httpOnly cookie"),
      ("c03", ["c05"], 25 * minute, "移除 localStorage 读写"),
      ("c04", ["c05"], hour, "合并 #142：登录接口测试"),
      ("c05", ["c06"], 2 * hour, "登录接口补齐 401 的用例"),
      ("c06", ["c07"], 5 * hour, "升级 vite 到 6.3"),
      ("c07", ["c08"], day + 2 * hour, "auth 中间件拆成两层"),
      ("c08", ["c09"], day + 5 * hour, "README 补本地开发步骤"),
      ("c09", ["c10"], 2 * day, "修复 CSRF token 过期"),
      ("c10", ["c11"], 2 * day + hour, "测试改用 msw"),
      ("c11", ["c12"], 3 * day, "登录页加「记住我」"),
      ("c12", ["c13"], 4 * day, "初始化 auth 模块"),
      ("c13", ["c14"], 5 * day, "接入 vitest"),
      ("c14", [], 6 * day, "项目骨架"),
    ]
    let commits = drawn.map {
      GitCommit(hash: $0.0, parents: $0.1, time: now - $0.2, author: "Jacoy", subject: $0.3)
    }
    let pills: [String: [GraphPill]] = [
      "c01": [GraphPill(kind: .worktree, name: "jacoy/cookie", previewStatus: .running)],
      "c03": [GraphPill(kind: .worktree, name: "jacoy/storage", previewStatus: .waiting)],
      "c04": [GraphPill(kind: .local, name: "main"), GraphPill(kind: .remote, name: "origin/main")],
    ]
    return GraphData(commits: commits, trunk: "c04", pills: pills)
  }()
}
