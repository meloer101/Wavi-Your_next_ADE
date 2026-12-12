// 批准 #N (PRD F26, Figma 146E; Electron reference src/renderer/issue-watch/approve.ts and git-actions/facts.ts
// `waitingIssue`): while a claimed issue one of the worktree's sessions handled waits for approval, the git button's
// primary is 批准 #N. A click takes the issue to the base with the button's own steps: 合并到基线 (squash, the message
// ending with `Closes #N`), then 推送 of the base. A step that stops says why under the button; the record is 已合并
// only once the push went through.
import Foundation
import WaviCore
import WaviKit

extension GitButtons {
  /// The claimed issue of one of the place's sessions that waits for approval, and that session; nil when none does,
  /// also once 批准 has merged it in this window.
  func waitingIssue(_ place: GitPlace) -> (record: IssueRecord, sessionId: String)? {
    let records = issueRecords()
    for id in place.sessions {
      guard let record = records.first(where: { $0.sessionId == id }) else { continue }
      if record.state == .awaiting && record.approval == nil && !approvedIssues.contains(record.key) {
        return (record, id)
      }
    }
    return nil
  }

  /// 批准: 合并 (closing the issue), then 推送 of the base; stops at the first step that does not go through.
  func approve(_ place: GitPlace) async {
    guard let waiting = waitingIssue(place) else { return }
    let path = place.path
    func fail(_ text: String) { show(path, ok: false, text: text) }
    // One chain at a time: a second click while it runs says so and starts nothing.
    guard approving[path] == nil else { return fail(String(ui: "正在合并或推送")) }
    approving[path] = waiting.record.number
    defer { approving[path] = nil }
    await reload(place, force: true)
    guard let read = reads[path] else { return fail(String(ui: "读不到改动")) }
    guard let ready = read.preflight?.ready else {
      if case .failed(let message, _) = read.preflight { return fail(message) }
      return fail(String(ui: "还在检查这个 worktree"))
    }
    let commits = ready.ahead
    closing[path] = waiting.record.number
    let merged = await runStep(.merge, place)
    closing[path] = nil
    guard merged else { return }
    approvedIssues.insert(waiting.record.key)
    // The merge moved the base to the squash commit: its new tip, which 推送 sends too.
    await reload(place, force: true)
    if let tip = reads[path]?.preflight?.ready?.head {
      await reportIssue(
        .object(
          JSONObject([
            ("key", .string(waiting.record.key)), ("type", .string("approved")), ("merge", .string(tip)),
            ("commits", .number(Double(commits))),
          ])))
    }
    guard await runStep(.pushBase, place) else { return }
    await reportIssue(.object(JSONObject([("key", .string(waiting.record.key)), ("type", .string("merged"))])))
  }
}
