// 看板 · GitHub's 交给 agent (PRD F9 v1.184, Figma 146D; Electron reference src/renderer/overview/GitHubDetail.tsx
// `taskFor` and new-session/hand-task.ts): the issue's detail becomes the 新建会话 sheet's task — the first message
// (`GitHubBoard.taskPrompt`), the branch named after the issue and the session's title `#N 标题` — and the session the
// sheet makes records the issue (`github`), which the board's row, the header's chip and 批准 #N read.
import Foundation
import WaviKit

/// What 新建会话 is opened with from an item (sheet-store.ts `SheetTask`, issues only).
struct HandTask: Equatable {
  /// `#139 结算页在 Safari 17 上白屏`: the session's title.
  let title: String
  let prompt: String
  let link: GitHubLink
  /// What the branch is named after.
  let itemTitle: String

  /// An issue's task; nil for a PR (its worktree would start from the PR's head, which 新建会话 cannot do yet).
  static func of(_ detail: BoardDetail, lang: Lang) -> HandTask? {
    guard detail.kind == .issue else { return nil }
    return HandTask(
      title: GitHubBoard.itemTitle(number: detail.number, title: detail.title),
      prompt: GitHubBoard.taskPrompt(detail, lang: lang),
      link: GitHubLink(repo: PullRequests.repoArg(detail.repo), kind: .issue, number: detail.number),
      itemTitle: detail.title)
  }
}

@MainActor
enum HandOff {
  /// The sheet's 创建 (MainWindow): a GUI session through GuiSessions, a terminal one through the store; with a hand
  /// task, its first message goes on the CLI's command line where the agent takes it, else it is typed in once the agent
  /// is ready, and the session takes the item's title and link (`handTask`).
  static func create(
    _ request: NewSessionRequest, hand: HandTask?, store: WorkspaceStore, terminals: Terminals, guis: GuiSessions
  ) -> String? {
    guard let hand else { return request.ui == .gui ? guis.create(request) : store.create(request) }
    let text = request.task?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    var id: String?
    var typeIn = false
    if request.ui == .gui {
      id = guis.create(request)
    } else if let agent = request.agent.agent, let text, AgentLaunch.promptOnCommandLine(agent) {
      var launch = AgentLaunchOptions()
      launch.initialPrompt = text
      id = store.create(request, launch: launch)
    } else {
      id = store.create(request)
      typeIn = text != nil && request.agent != .shell
    }
    guard let id else { return nil }
    store.updateSession(id) { session in
      session.title = hand.title
      session.titleSource = .prompt
      session.github = hand.link
    }
    if typeIn, let text {
      let driver = SessionDriver(store: store, terminals: terminals, guis: guis)
      Task { _ = await driver.send(id, text) }
    }
    #if DEBUG
      GitBoardsProbe.handed.append((request, id))
    #endif
    return id
  }
}

extension String {
  fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}
