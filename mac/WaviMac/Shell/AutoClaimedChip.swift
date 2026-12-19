// 自动领取 #N in the session header (PRD F26, Figma 146E; Electron reference src/renderer/session-header/SessionHeader
// .tsx `AutoClaimed`): the issue the shown session was claimed for; a click opens 看板 · GitHub on that issue's detail.
import SwiftUI
import WaviKit

/// The shown session's claimed issue and what a click on it does.
struct AutoClaimed {
  let number: Int
  let root: String
  let open: @MainActor () -> Void

  /// The record 自动领取 keeps for `session` (issue-watch/model.ts `recordForSession`), with its project's root.
  @MainActor
  static func of(
    session: String, records: [IssueRecord], store: WorkspaceStore,
    open: @escaping @MainActor (_ root: String, _ number: Int) -> Void
  ) -> AutoClaimed? {
    guard let record = records.first(where: { $0.sessionId == session }),
      let root = store.file.projects.first(where: { $0.id == record.projectId })?.rootPath
    else { return nil }
    return AutoClaimed(number: record.number, root: root) { open(root, record.number) }
  }
}

struct AutoClaimedChip: View {
  let claimed: AutoClaimed

  var body: some View {
    Button {
      claimed.open()
    } label: {
      Label {
        Text("自动领取 #\(String(claimed.number))")
      } icon: {
        Image(systemName: "questionmark.circle")
      }
      .labelStyle(.titleAndIcon)
      .font(.system(size: 13))
      .padding(.horizontal, 8)
    }
    .buttonStyle(StateButtonStyle(bleed: EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0)))
    .help(Text("自动领取的 issue · 点击看详情"))
  }
}
