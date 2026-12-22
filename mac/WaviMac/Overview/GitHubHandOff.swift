// 看板 · GitHub's 交给 agent (PRD F9 v1.184, Figma 146D; Electron reference src/renderer/overview/GitHubDetail.tsx
// `taskFor` and new-session/hand-task.ts): the item's detail becomes the 新建会话 sheet's task — the first message
// (`GitHubBoard.taskPrompt`), the branch named after the item and the session's title `#N 标题` — and the session the
// sheet makes records the item (`github`), which the board's row, the header's chip and 批准 #N read. A PR's head is
// fetched first (`prStart`): its worktree starts there, on the PR's own branch when no local branch has that name,
// based on the branch it merges into.
import Foundation
import WaviKit

/// What 新建会话 is opened with from an item (sheet-store.ts `SheetTask`).
struct HandTask: Equatable {
  /// `#139 结算页在 Safari 17 上白屏`: the session's title.
  let title: String
  let prompt: String
  let link: GitHubLink
  /// What the branch is named after.
  let itemTitle: String
  /// A PR's head as fetched (`refs/remotes/<remote>/<head>` or `refs/wavi/pull/<n>`): where its worktree starts.
  var startAt: String?
  /// A same-repository PR's head branch, the new branch's name while no local branch has it (nil for a fork's PR).
  var headRef: String?
  /// The branch a PR merges into: the sheet's 基于.
  var baseRef: String?

  /// An issue's task; a PR's needs its head fetched first (`pr`).
  static func of(_ detail: BoardDetail, lang: Lang) -> HandTask? {
    guard detail.kind == .issue else { return nil }
    return HandTask(
      title: GitHubBoard.itemTitle(number: detail.number, title: detail.title),
      prompt: GitHubBoard.taskPrompt(detail, lang: lang),
      link: GitHubLink(repo: PullRequests.repoArg(detail.repo), kind: .issue, number: detail.number),
      itemTitle: detail.title)
  }

  /// A PR's task once its head is fetched (`taskFor`): a fork's PR says so in the first message.
  static func pr(_ detail: BoardDetail, startAt: String, baseRef: String, headRef: String?, lang: Lang) -> HandTask {
    HandTask(
      title: GitHubBoard.itemTitle(number: detail.number, title: detail.title),
      prompt: GitHubBoard.taskPrompt(detail, forkPr: headRef == nil, lang: lang),
      link: GitHubLink(repo: PullRequests.repoArg(detail.repo), kind: .pr, number: detail.number),
      itemTitle: detail.title, startAt: startAt, headRef: headRef, baseRef: baseRef)
  }
}

@MainActor
enum HandOff {
  /// The sheet's 创建 (MainWindow): a GUI session through GuiSessions, a terminal one through the store. Its 任务 (PRD
  /// v1.327 ①) goes on the CLI's command line where the agent takes it, else it is typed in once the agent is ready
  /// (`sendFirstMessage`); with a hand task the session also takes the item's title and link (`handTask`).
  static func create(
    _ request: NewSessionRequest, hand: HandTask?, store: WorkspaceStore, terminals: Terminals, guis: GuiSessions
  ) -> String? {
    let trimmed = request.task?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    let text = trimmed.map { value in
      request.agent.agent.map { Dispatch.withFirstMessageHint(value, agent: $0, ui: request.ui == .gui ? .gui : .cli) }
        ?? value
    }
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
    if let hand {
      store.updateSession(id) { session in
        session.title = hand.title
        session.titleSource = .prompt
        session.github = hand.link
      }
    }
    if typeIn, let text {
      // hand-task.ts `sendFirstMessage`: the session starts now even if nothing shows it, and the message is typed in
      // once its worktree is made and its agent is up.
      let driver = SessionDriver(store: store, terminals: terminals, guis: guis)
      let input = SessionInput(store: store, terminals: terminals, guis: guis)
      let status = guis.status
      Task {
        await driver.startEagerly(id, gui: false)
        guard await SessionInput.whenAgentReady(id, status: status) else {
          print("[new-session] the task did not reach the agent: the agent didn't start within 30 s")
          return
        }
        do {
          try await input.submit(id, text)
        } catch {
          print("[new-session] the task did not reach the agent: \(error)")
        }
      }
    }
    #if DEBUG
      if hand != nil { GitBoardsProbe.handed.append((request, id)) }
    #endif
    return id
  }
}

extension String {
  fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}
