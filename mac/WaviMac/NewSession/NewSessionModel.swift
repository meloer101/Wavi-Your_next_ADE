// The new-session sheet's decisions (src/renderer/new-session/model.ts, src/shared/new-session.ts,
// src/shared/gui-agents.ts; PRD F4 / F23, Figma 138F): what 创建 does with the form, what blocks it, the 界面 row per
// agent and the agent list. Plain values and functions, so the sheet only draws them and the check reads them.
import Foundation
import Observation
import WaviKit

/// A branch 基于 can start from (src/shared/new-session.ts `NewSessionBranch`).
struct BranchState: Hashable {
  let name: String
  var remote = false
  /// The worktree that has it checked out, if any.
  var worktreePath: String?
  /// Checked out in the project's main folder (a base like any other).
  var inMainCheckout = false

  /// Checked out in a linked worktree: picking it opens another session there instead (Figma 15C).
  var elsewhere: Bool { !remote && worktreePath != nil && !inMainCheckout }
}

/// A project's git state as the sheet needs it (src/shared/new-session.ts `NewSessionInfo`).
struct ProjectGitState {
  var repo = true
  /// Its git state could not be read at all (NewSessionSheet.tsx's `'error'`): only 当前目录, with its own reason.
  var unreadable = false
  var defaultBranch: String?
  var currentBranch: String?
  var branches: [BranchState] = []
  /// Where new worktrees go (`~/.tr/worktrees/<repo>`).
  var worktreesDir = ""
  var takenFolders: [String] = []
  /// The first `.worktreeinclude` matches; `includeCount` is all of them.
  var includeFiles: [String] = []
  var includeCount = 0
  var hasSetup = false
  /// The generated `<prefix>/<two words>` name, until the user types one.
  var suggestedBranch = ""
  /// The user's branch prefix (`jacoy/`): 定时任务's and 自动领取's branches start with it.
  var prefix = ""

  init(
    repo: Bool = true, unreadable: Bool = false, defaultBranch: String? = nil, currentBranch: String? = nil,
    branches: [BranchState] = [], worktreesDir: String = "", takenFolders: [String] = [], includeFiles: [String] = [],
    hasSetup: Bool = false, suggestedBranch: String = ""
  ) {
    self.repo = repo
    self.unreadable = unreadable
    self.defaultBranch = defaultBranch
    self.currentBranch = currentBranch
    self.branches = branches
    self.worktreesDir = worktreesDir
    self.takenFolders = takenFolders
    self.includeFiles = includeFiles
    includeCount = includeFiles.count
    self.hasSetup = hasSetup
    self.suggestedBranch = suggestedBranch
  }

  /// What WaviCore read (`WorktreeCreateService.newSessionInfo`), with a generated branch name no local branch has
  /// (NewSessionSheet.tsx `generated`).
  init(_ info: NewSessionInfo) {
    self.init(
      repo: info.repo, defaultBranch: info.defaultBranch, currentBranch: info.currentBranch,
      branches: info.branches.map {
        BranchState(name: $0.name, remote: $0.remote, worktreePath: $0.worktreePath, inMainCheckout: $0.inMainCheckout)
      },
      worktreesDir: info.worktreesDir, takenFolders: info.takenFolders, includeFiles: info.includeFiles,
      hasSetup: info.hasSetup,
      suggestedBranch: info.repo
        ? NewSession.generateBranchName(
          prefix: info.prefix, taken: Set(info.branches.filter { !$0.remote }.map(\.name))) : "")
    includeCount = info.includeCount
    prefix = info.prefix
  }

  /// A folder whose git state could not be read.
  static let unreadableState = ProjectGitState(repo: false, unreadable: true)

  /// The project's default branch, else the checked-out one, else the first local one (`defaultBase`).
  var defaultBase: String? {
    defaultBranch ?? currentBranch ?? branches.first { !$0.remote }?.name
  }

  /// 本地分支 (the default first, then by name) and 远程分支 (no `*/HEAD`, none that also exists locally).
  var grouped: (local: [BranchState], remote: [BranchState]) {
    let local = branches.filter { !$0.remote }.sorted {
      ($0.name == defaultBranch ? 0 : 1, $0.name) < ($1.name == defaultBranch ? 0 : 1, $1.name)
    }
    let localNames = Set(local.map(\.name))
    let remote = branches.filter { branch in
      guard branch.remote, !branch.name.hasSuffix("/HEAD") else { return false }
      let short = branch.name.split(separator: "/", maxSplits: 1).last.map(String.init) ?? branch.name
      return !localNames.contains(short)
    }
    .sorted { $0.name < $1.name }
    return (local, remote)
  }
}

/// Which agent CLIs and helper programs are on the login shell's PATH (`AgentAvailability`).
struct AgentAvailability {
  var agents: Set<CliAgent> = []
  /// GUI adapters and separate terminal UIs (amp-acp, dsh-tui).
  var programs: Set<String> = []

  func installed(_ binary: String) -> Bool {
    programs.contains(binary) || agents.contains { $0.spec.binary == binary }
  }

  /// 已安装: Claude Code and Codex always (a missing one says so in its terminal), every other CLI when it is found.
  var listed: [CliAgent] { CliAgent.allCases.filter { $0.spec.listedWhenMissing || agents.contains($0) } }
  var missing: Int { CliAgent.allCases.count - listed.count }
}

/// What a GUI session of an agent needs (gui-agents.ts `AGENT_GUI` / `guiAvailability`).
enum GuiAvailability {
  case available
  case needsAdapter(binary: String, install: String)
  case cliOnly(reason: LocalizedStringResource)

  static func of(_ agent: CliAgent, _ availability: AgentAvailability) -> GuiAvailability {
    switch agent {
    case .crush: return .cliOnly(reason: "Crush 没有 ACP，只能用 CLI")
    case .antigravity: return .cliOnly(reason: "Antigravity 的 ACP 服务要另外下载，Wavi 还不支持")
    case .amp where !availability.installed("amp-acp"):
      return .needsAdapter(binary: "amp-acp", install: "npm install -g amp-acp")
    default: return .available
    }
  }
}

/// The 界面 row for an agent (model.ts `uiRow`): the value the session gets and which segment is off and why.
struct UiRow {
  var value: SessionUi
  var guiDisabled = false
  /// Hover text of the disabled GUI segment (CLI only).
  var guiReason: LocalizedStringResource?
  var cliDisabled = false
  /// What to install first: the GUI's adapter (Amp) or the CLI's terminal UI (DeepSeek Harness).
  var needs: (binary: String, install: String, forGui: Bool)?
  /// The value is the other segment because the chosen one is not possible: it is not remembered.
  var forced = false

  /// Nil for a plain terminal, which has no 界面.
  static func of(_ kind: AgentKind, choice: SessionUi, _ availability: AgentAvailability) -> UiRow? {
    guard let agent = kind.agent else { return nil }
    switch GuiAvailability.of(agent, availability) {
    case .available:
      if let tui = agent.spec.tui, !availability.installed(tui.binary) {
        return UiRow(
          value: .gui, cliDisabled: true, needs: (tui.binary, tui.install, false), forced: choice == .cli)
      }
      return UiRow(value: choice)
    case .needsAdapter(let binary, let install):
      return UiRow(value: .cli, guiDisabled: true, needs: (binary, install, true), forced: choice == .gui)
    case .cliOnly(let reason):
      return UiRow(value: .cli, guiDisabled: true, guiReason: reason, forced: choice == .gui)
    }
  }
}

/// Why a typed branch name cannot be created (`branchNameProblem`).
enum BranchProblem: Equatable {
  case empty
  case invalid
  case exists

  static func of(_ name: String, branches: [BranchState]) -> BranchProblem? {
    if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .empty }
    if !validRefName(name) || name.hasPrefix("refs/") || name == "HEAD" { return .invalid }
    return branches.contains { !$0.remote && $0.name == name } ? .exists : nil
  }

  /// git's ref name rules (src/shared/git-graph/log.ts `isValidRefName`).
  static func validRefName(_ name: String) -> Bool {
    guard !name.isEmpty, name.utf16.count <= 255, name != "@" else { return false }
    if name.hasPrefix("-") || name.hasPrefix("/") || name.hasSuffix("/") || name.hasSuffix(".") { return false }
    if name.contains("..") || name.contains("@{") || name.contains("//") { return false }
    if name.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7f }) { return false }
    if name.contains(where: { "~^:?*[\\".contains($0) }) { return false }
    return name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
      !$0.hasPrefix(".") && !$0.hasSuffix(".lock")
    }
  }

  func text(_ name: String) -> LocalizedStringResource {
    switch self {
    case .empty: "分支名不能为空"
    case .invalid: "git 不接受这个分支名：不能有空格和 ~ ^ : ? * [ \\，不能以 - 开头"
    case .exists: "分支 \(name) 已经存在。换个名字，或在「基于」里直接选它"
    }
  }
}

/// What 创建 does (model.ts `CreatePlan`).
enum CreatePlan: Equatable {
  /// 当前目录: a session in the project's main checkout, git untouched.
  case current
  /// 基于 is a branch another worktree has out: another session in that worktree.
  case existing(path: String, branch: String)
  /// 新 worktree, created before the session starts.
  case worktree(path: String, branch: String, base: String, folder: String, prepare: Bool)
}

/// One 创建: what the session will be. WorkspaceStore adds it; the preview only records it.
struct NewSessionRequest: Equatable {
  let project: String
  let plan: CreatePlan
  let agent: AgentKind
  /// Nil for a plain terminal.
  let ui: SessionUi?
  /// The first message, sent once the agent is up; nil when there is none (or the session is a terminal).
  let task: String?
  /// 作为 leader (PRD F21 v1.198): the session becomes its project's leader once added.
  var leader = false
  /// 交给 agent on a PR: the fetched head its new worktree starts at (WorktreeCreateRequest.startAt).
  var startAt: String?
}

/// The requests 创建 made in this run of the app (what NewSessionCheck reads).
@MainActor
enum NewSessionRequests {
  private(set) static var last: NewSessionRequest?
  private(set) static var count = 0

  static func record(_ request: NewSessionRequest) {
    last = request
    count += 1
  }
}

/// Per-project choices 新建会话 remembers (workspace.json `newSessionWorkdir` / `newSessionAgent` / `newSessionUi`):
/// WorkspaceStore reads them on launch and writes them with each session it adds.
@MainActor
enum NewSessionMemory {
  static var workdir: [String: Workdir] = [:]
  static var agent: [String: AgentKind] = [:]
  static var ui: [String: SessionUi] = [:]
}

/// The line a session shows when its worktree could not be created (model.ts `createFailureText` inside creation.ts's
/// `failed`): git's own first line for a git failure, without `fatal: `.
func worktreeFailureText(_ reason: WorktreeCreateRefusal?, message: String?) -> String {
  let why: String
  switch reason {
  case .branchExists: why = String(ui: "分支已经存在")
  case .folderExists: why = String(ui: "文件夹已经存在")
  case .baseMissing: why = String(ui: "找不到「基于」的分支")
  case .notARepo: why = String(ui: "项目文件夹不是 git 仓库")
  case .invalid: why = String(ui: "参数无效")
  case .git:
    let line = message?.split(separator: "\n", omittingEmptySubsequences: false)
      .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    why =
      line.map { String($0).replacingOccurrences(of: "^fatal:\\s*", with: "", options: .regularExpression) }
      ?? String(ui: "git 出错了")
  case nil: why = message ?? ""
  }
  return String(ui: "没能创建 worktree：\(why)")
}

/// The worktree folder for a branch: its last segment made safe, numbered when taken (`folderNameFor`).
func worktreeFolder(for branch: String, taken: Set<String>) -> String {
  let last = branch.split(separator: "/").last.map(String.init) ?? ""
  var safe = last.replacingOccurrences(of: "[^A-Za-z0-9._-]+", with: "-", options: .regularExpression)
  safe = safe.replacingOccurrences(of: "^[-.]+|[-.]+$", with: "", options: .regularExpression)
  let base = safe.isEmpty ? "worktree" : String(safe.prefix(80))
  if !taken.contains(base) { return base }
  var n = 2
  while taken.contains("\(base)-\(n)") { n += 1 }
  return "\(base)-\(n)"
}

/// The worktree the sheet opens on (the right panel's + 新建会话, `Overlays.newSessionWorktree`): its project is chosen
/// and 当前目录 is its folder.
struct PresetWorktree: Equatable {
  let projectID: String
  let path: String
  let branch: String
  let isMain: Bool
}

/// Everything the sheet is opened with: the projects and, per project, its git state; the agents found.
struct NewSessionSource {
  struct Project: Identifiable {
    let id: String
    let name: String
    /// Nil until read (the sheet then waits for it before a worktree can be made).
    var git: ProjectGitState?
  }

  var projects: [Project]
  var agents: AgentAvailability
  var home = NSHomeDirectory()
  /// Reads the git state of a project (by id) whose `git` is nil; the sheet asks once per project it shows.
  var readGit: (@MainActor (String) async -> ProjectGitState)?
  /// 界面 is offered (GUI sessions); without it every session is a terminal.
  var guiSessions = true
  /// The worktree the sheet opens on; nil for ⌘N and the other ways in.
  var worktree: PresetWorktree?
  /// 看板 · GitHub's 交给 agent: the item's task, title and link (sheet-store.ts `SheetTask`).
  var hand: HandTask?
  /// 作为 leader is offered (设置 · 自动化 · leader 会话 on): nil when it is not.
  var leader: LeaderOffer?
}

/// What 作为 leader needs to know (NewSessionSheet.tsx `leaderAllowed`): the projects that have no leader, whether the
/// sheet opens with it on (the project menu's 新建 leader…), and what keeps Codex from leading here.
struct LeaderOffer {
  var leaderless: Set<String>
  var on = false
  var check: LeaderCheck?
}

/// The sheet's form: the user's choices over the project's defaults (NewSessionSheet.tsx `Sheet`). A fresh one per
/// opening, so a sheet never shows the last one's leftovers.
@MainActor
@Observable
final class NewSessionForm {
  let source: NewSessionSource
  var projectID: String?
  var workdirChoice: Workdir?
  var baseChoice: String?
  var branchInput: String?
  var agentChoice: AgentKind?
  var uiChoice: SessionUi?
  var prepareChoice = true
  var advancedOpen = false
  var task = ""
  /// The 作为 leader switch as the user set it; nil: as the sheet opened.
  var leaderChoice: Bool?
  /// Git states read while the sheet is open, by project id.
  private(set) var read: [String: ProjectGitState] = [:]

  init(source: NewSessionSource, project: String?, task: String = "") {
    self.source = source
    let wanted = source.worktree?.projectID ?? project
    projectID = wanted.flatMap { id in source.projects.first { $0.id == id }?.id } ?? source.projects.first?.id
    self.task = source.hand?.prompt ?? task
  }

  var project: NewSessionSource.Project? { source.projects.first { $0.id == projectID } }
  var git: ProjectGitState? { project.flatMap { $0.git ?? read[$0.id] } }
  var notRepo: Bool { git?.repo == false }

  /// 作为 leader is offered for this project: the setting is on, the project has no leader, no GitHub task is handed.
  var leaderOffered: Bool {
    guard let offer = source.leader, let projectID, source.hand == nil else { return false }
    return offer.leaderless.contains(projectID)
  }

  /// The session will be the project's leader: it runs in the main checkout, in a terminal, without 高级.
  var leader: Bool { leaderOffered && (leaderChoice ?? source.leader?.on ?? false) }

  /// Why the chosen agent cannot lead here, while 作为 leader is on (the agent menu's note, Figma 81C).
  var leaderBlock: String? {
    leader ? Dispatch.leaderBlock(agent, ui: .cli, check: source.leader?.check, lang: AppLang.lang) : nil
  }

  /// Reads the chosen project's git state when the source has none (NewSessionSheet.tsx's `newSessionInfo` effect).
  func loadGit() async {
    guard let project, project.git == nil, read[project.id] == nil, let readGit = source.readGit else { return }
    let state = await readGit(project.id)
    read[project.id] = state
  }

  func chooseProject(_ id: String) {
    guard id != projectID else { return }
    projectID = id
    (workdirChoice, baseChoice, branchInput, agentChoice, uiChoice) = (nil, nil, nil, nil, nil)
    prepareChoice = true
  }

  /// 工作目录 (WaviKit's `Workdir`): the choice made, else 当前目录 when the sheet opened on a worktree of the project,
  /// else what the project used last (`initialWorkdir`).
  var workdir: Workdir {
    if notRepo || leader { return .current }
    if let workdirChoice { return workdirChoice }
    // 交给 agent makes a worktree session (NewSessionSheet.tsx: `task ? 'worktree' : …`).
    if source.hand != nil { return .worktree }
    if presetWorktree != nil { return .current }
    return NewSession.initialWorkdir(NewSessionMemory.workdir, projectId: projectID ?? "", repo: true)
  }

  /// The worktree the sheet opened on, while its project is the one chosen.
  var presetWorktree: PresetWorktree? { source.worktree.flatMap { $0.projectID == projectID ? $0 : nil } }

  /// What 当前目录 has checked out: the preset linked worktree's branch, else the main checkout's.
  var currentBranch: String? {
    if let preset = presetWorktree, !preset.isMain { return preset.branch }
    return git?.currentBranch
  }

  /// 当前目录: the preset linked worktree's folder (another session there), else the project's main checkout; a leader
  /// always the main checkout.
  private var currentPlan: CreatePlan {
    guard !leader, let preset = presetWorktree, !preset.isMain else { return .current }
    return .existing(path: preset.path, branch: preset.branch)
  }

  var agent: AgentKind {
    let chosen = agentChoice ?? projectID.flatMap { NewSessionMemory.agent[$0] } ?? .agent(.claude)
    // A leader is a terminal Claude Code or Codex: any other remembered agent gives way to Claude Code.
    return leader && !Dispatch.canLead(chosen) ? .agent(.claude) : chosen
  }

  var ui: UiRow? {
    guard
      var row = UiRow.of(
        agent, choice: uiChoice ?? projectID.flatMap { NewSessionMemory.ui[$0] } ?? .gui, source.agents)
    else { return nil }
    if leader {
      row.value = .cli
      row.guiDisabled = true
      row.guiReason = "GUI 会话还不能当 leader"
      row.forced = true
    }
    return row
  }

  var base: String? {
    baseChoice ?? (localPrBranch?.elsewhere == true ? localPrBranch?.name : nil) ?? source.hand?.baseRef
      ?? git?.defaultBase
  }

  /// 交给 agent on a PR whose branch is already here: checked out in a worktree, the session opens there (it becomes 基于);
  /// otherwise the new branch takes the item's name and still starts at the PR head (NewSessionSheet.tsx).
  private var localPrBranch: BranchState? {
    guard let head = source.hand?.headRef else { return nil }
    return git?.branches.first { !$0.remote && $0.name == head }
  }
  var baseBranch: BranchState? { git?.branches.first { $0.name == base } }
  var branch: String { branchInput ?? handBranch ?? git?.suggestedBranch ?? "" }

  /// 交给 agent: a same-repository PR's own branch while no local branch has it, else the branch named after the item
  /// (`startBranch`), numbered past the project's local branches.
  private var handBranch: String? {
    guard let hand = source.hand, let git, git.repo else { return nil }
    return GitHubBoard.startBranch(
      prefix: git.prefix, kind: hand.link.kind == .pr ? .pr : .issue, number: hand.link.number, title: hand.itemTitle,
      headRef: hand.headRef, taken: Set(git.branches.filter { !$0.remote }.map(\.name)))
  }

  /// The branch another worktree has out, when 基于 points at one.
  var elsewhere: BranchState? { workdir == .worktree && baseBranch?.elsewhere == true ? baseBranch : nil }
  var prepareText: String? {
    guard let git else { return nil }
    let setup = git.hasSetup ? String(ui: "运行 setup 脚本") : nil
    guard git.includeCount > 0 else { return setup }
    let shown = git.includeFiles.prefix(2).joined(separator: String(ui: "、"))
    let copy =
      git.includeCount > 2
      ? String(ui: "复制 \(shown) 等 \(git.includeCount) 项") : String(ui: "复制 \(shown)")
    return setup.map { String(ui: "\(copy)，\($0)") } ?? copy
  }

  var prepare: Bool { prepareChoice && prepareText != nil }
  var showsAdvanced: Bool { !leader && git?.repo == true && workdir == .worktree && elsewhere == nil }
  var folder: String { worktreeFolder(for: branch, taken: Set(git?.takenFolders ?? [])) }
  var folderPath: String { tilde("\(git?.worktreesDir ?? "")/\(folder)") }

  /// What 创建 does, or nil while it cannot: git state not read, no base, a branch name git would refuse.
  var plan: CreatePlan? {
    if workdir == .current || notRepo { return currentPlan }
    guard let git, let base = baseBranch else { return nil }
    if base.elsewhere, let path = base.worktreePath { return .existing(path: path, branch: base.name) }
    if branchProblem != nil { return nil }
    return .worktree(
      path: "\(git.worktreesDir)/\(folder)", branch: branch, base: base.name, folder: folder, prepare: prepare)
  }

  var branchProblem: BranchProblem? {
    guard let git, showsAdvanced else { return nil }
    return BranchProblem.of(branch, branches: git.branches)
  }

  /// 创建并发送 when there is a first message for an agent, else 创建.
  var sends: Bool { showsTask && !task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  /// 任务 (PRD v1.327 ①): every agent session has it, empty allowed; 终端 and 作为 leader do not (NewSessionSheet.tsx
  /// `takesTask`).
  var showsTask: Bool { agent != .shell && !leader }
  /// The longest first message the sheet sends, in UTF-16 units as the Electron sheet counts (new-session/model.ts
  /// `TASK_MAX`).
  static let taskMax = 32_768
  /// A first message past `taskMax`: the sheet says so and 创建 is off.
  var taskTooLong: Bool { sends && task.utf16.count > Self.taskMax }
  var canCreate: Bool { project != nil && plan != nil && leaderBlock == nil && !taskTooLong }

  /// The request 创建 makes, remembering the project's choices as the Electron app does (a forced value is not one).
  func create() -> NewSessionRequest? {
    guard let project, let plan, canCreate else { return nil }
    // 当前目录 because the sheet opened on a worktree is not a choice either.
    if workdirChoice != nil || presetWorktree == nil {
      NewSessionMemory.workdir = NewSession.rememberWorkdir(
        NewSessionMemory.workdir, projectId: project.id, choice: workdir, repo: !notRepo)
    }
    NewSessionMemory.agent[project.id] = agent
    if source.guiSessions, let ui, !ui.forced { NewSessionMemory.ui[project.id] = ui.value }
    var request = NewSessionRequest(
      project: project.id, plan: plan, agent: agent, ui: ui.map { source.guiSessions ? $0.value : .cli },
      task: sends ? task : nil, leader: leader)
    if case .worktree = plan { request.startAt = source.hand?.startAt }
    NewSessionRequests.record(request)
    return request
  }

  /// `/Users/x/…` → `~/…` for display.
  func tilde(_ path: String) -> String {
    let home = source.home
    guard !home.isEmpty, path == home || path.hasPrefix(home + "/") else { return path }
    return "~" + path.dropFirst(home.count)
  }
}
