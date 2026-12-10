// 合并到 <base> (PRD F4, Figma 05; the Electron app's src/renderer/panels/merge/MergeSheet.tsx and model.ts): the
// precheck as a short checklist (ahead, behind, conflicts, uncommitted work, an upstream the base has not pulled), then
// 合并. Local only: ShipService.shipToMain, as the Electron sheet runs it — the base is fast-forwarded to its upstream
// first, then one squash commit on it, titled after the session; nothing is pushed and the worktree stays. Nothing is
// changed until 合并 is pressed: the sheet is the confirmation. Git runs off the main actor; the sheet keeps values.
import AppKit
import SwiftUI
import Synchronization
import WaviCore
import WaviKit

/// One line of the checklist: `muted` is a plain fact, neither good nor bad (还没有自己的提交).
struct MergeCheckLine: Equatable, Identifiable {
  enum Tone: Equatable {
    case ok, warn, error, working, muted
  }

  let tone: Tone
  let text: String
  /// Right-aligned, monospaced (↑3, ↓1).
  var meta: String?

  var id: String { text }
}

/// What the sheet says about a precheck and a result (merge/model.ts). Pure.
enum MergeLines {
  static func operation(_ op: GitOperation) -> String {
    switch op {
    case .merge: String(localized: "worktree.operation.merge", defaultValue: "合并")
    case .rebase: String(localized: "worktree.operation.rebase", defaultValue: "变基")
    case .cherryPick: "cherry-pick"
    case .revert: "revert"
    }
  }

  /// One line for a blocker; the sheet offers nothing but 关闭 then (`blockerText`).
  static func blockerText(_ blocker: MergeBlocker, branch: String, base: String) -> String {
    switch blocker {
    case .detached: return String(localized: "这个 worktree 不在任何分支上")
    case .noBase: return String(localized: "不知道要合并到哪个分支")
    case .baseMissing(let missing): return String(localized: "\(missing) 不是本地分支")
    case .busy(let at, let op):
      let place = at == .worktree ? String(localized: "这个 worktree") : String(localized: "\(base) 所在的目录")
      return String(localized: "\(place)正在\(operation(op))，先完成或中止它")
    case .nothing(let merged):
      return merged
        ? String(localized: "\(branch) 已经全部合并到 \(base)") : String(localized: "\(branch) 还没有自己的提交")
    case .oldGit: return String(localized: "git 版本太旧，需要 2.38 或更新")
    case .baseDirty(let files):
      let list = files.joined(separator: String(localized: "、"))
      return String(localized: "\(base) 所在的目录有未提交的改动，和这次合并改到了同样的文件：\(list)")
    case .main: return String(localized: "这是项目主目录，没有要合并到的分支")
    case .worktreeDirty: return String(localized: "worktree 里有未提交的改动，不能 rebase")
    case .unverified(let message): return String(localized: "检查失败：\(message)")
    }
  }

  /// Nothing to merge (Figma 30B / 30C): one line saying where the branch stands, then 关闭.
  static func nothingToMerge(_ check: MergePrecheck) -> Bool {
    if case .nothing = check.blocker { return true }
    return false
  }

  /// The checklist under the title, most important first (`checkLines`).
  static func checkLines(_ check: MergePrecheck) -> [MergeCheckLine] {
    if case .nothing(let merged) = check.blocker {
      let text = blockerText(.nothing(merged: merged), branch: check.branch, base: check.base)
      let first =
        merged
        ? MergeCheckLine(tone: .ok, text: text, meta: String(check.head.prefix(7)))
        : MergeCheckLine(tone: .muted, text: text, meta: String(localized: "领先 0"))
      return [first] + uncommittedLines(check)
    }
    if let blocker = check.blocker {
      return [MergeCheckLine(tone: .error, text: blockerText(blocker, branch: check.branch, base: check.base))]
    }
    var lines = [
      MergeCheckLine(tone: .ok, text: String(localized: "领先 \(check.base) \(check.ahead) 个提交"), meta: "↑\(check.ahead)")
    ]
    if !check.conflicts.isEmpty {
      lines.append(
        MergeCheckLine(
          tone: .warn,
          text: check.behind > 0
            ? String(localized: "\(check.base) 有 \(check.behind) 个新提交，与本分支冲突")
            : String(localized: "与 \(check.base) 冲突"),
          meta: check.behind > 0 ? "↓\(check.behind)" : nil))
    } else if check.behind > 0 {
      lines.append(
        MergeCheckLine(
          tone: .ok, text: String(localized: "\(check.base) 有 \(check.behind) 个新提交，可以自动合并"),
          meta: "↓\(check.behind)"))
    }
    lines += uncommittedLines(check)
    if let upstream = check.upstream, check.upstreamAhead > 0 {
      lines.append(
        MergeCheckLine(
          tone: .warn, text: String(localized: "\(upstream) 有 \(check.upstreamAhead) 个提交还没拉到本地 \(check.base)")))
    }
    return lines
  }

  static func uncommittedLines(_ check: MergePrecheck) -> [MergeCheckLine] {
    guard let count = check.uncommitted else {
      return [MergeCheckLine(tone: .warn, text: String(localized: "读不出 worktree 里有没有未提交的改动"))]
    }
    if count > 0 {
      return [MergeCheckLine(tone: .warn, text: String(localized: "worktree 里有 \(count) 个未提交的改动，不会合并进去"))]
    }
    return []
  }

  /// Lines after a merge: the squash commit on the local base (`resultLines`).
  static func resultLines(commit: String, base: String) -> [MergeCheckLine] {
    [MergeCheckLine(tone: .ok, text: String(localized: "已合并到 \(base)"), meta: String(commit.prefix(7)))]
  }
}

/// The Worktree view's git: the app's language, and the one ShipService every 合并 goes through (one merge per
/// worktree at a time), told the workspace's project roots.
enum WorktreeGit {
  static let lang: Lang = Bundle.main.preferredLocalizations.first == "en" ? .en : .zh
  static let runner = GitRunner(lang: lang)
  /// The workspace's project roots (their resolved paths too): the only roots ShipService accepts.
  private static let roots = Mutex<Set<String>>([])

  static func setProjectRoots(_ paths: [String]) {
    var set = Set(paths)
    for path in paths { set.insert(URL(fileURLWithPath: path).resolvingSymlinksInPath().path) }
    roots.withLock { $0 = set }
  }

  static let ship: ShipService = {
    let isProjectRoot: @Sendable (String) -> Bool = { root in
      let real = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
      return roots.withLock { $0.contains(root) || $0.contains(real) }
    }
    let prs = PullRequestService(
      gh: GhClient(lang: lang), runner: runner, lang: lang, isProjectRoot: isProjectRoot, confirm: { _ in false })
    return ShipService(prs: prs, lang: lang, isProjectRoot: isProjectRoot)
  }()
}

@MainActor
@Observable
final class MergeSheetModel: Identifiable {
  enum Phase: Equatable {
    case checking
    case failedCheck(String)
    case ready(MergePrecheck)
    case merging(MergePrecheck)
    case done(MergePrecheck, [MergeCheckLine])
  }

  /// The project's root and the worktree whose branch is merged, as git lists it.
  let root: String
  let worktreePath: String
  /// The squash commit's subject: the worktree's agent session's title (nil: the branch's subjects).
  let title: String?

  private(set) var phase = Phase.checking
  /// A merge that did not happen, in ShipService's words.
  private(set) var failure: String?
  /// 分支或基线在检查之后又变了，已重新检查.
  private(set) var note: String?
  @ObservationIgnored private var checking: Task<Void, Never>?

  init(root: String, worktreePath: String, title: String?) {
    self.root = root
    self.worktreePath = worktreePath
    self.title = title
  }

  nonisolated var id: String { worktreePath }

  /// The precheck as read, while it is shown.
  var shown: MergePrecheck? {
    switch phase {
    case .ready(let check), .merging(let check), .done(let check, _): check
    case .checking, .failedCheck: nil
    }
  }

  var ready: MergePrecheck? {
    if case .ready(let check) = phase { return check }
    return nil
  }

  /// Git says it can merge: no blocker, no conflict. (The Electron sheet's `[scripts] test` gate is not ported yet.)
  var mergeable: Bool { ready.map { $0.blocker == nil && $0.conflicts.isEmpty } ?? false }

  /// Nothing to merge: the sheet says where the branch stands and offers 关闭.
  var settled: Bool { ready.map(MergeLines.nothingToMerge) ?? false }

  var merging: Bool {
    if case .merging = phase { return true }
    return false
  }

  var isDone: Bool {
    if case .done = phase { return true }
    return false
  }

  /// The conflicted files while the check is shown (not after a merge).
  var conflicts: [MergeConflict] {
    if case .done = phase { return [] }
    return shown?.conflicts ?? []
  }

  /// Reads the precheck (when the sheet opens, and again after a merge found things moved).
  func check() {
    phase = .checking
    checking?.cancel()
    let (root, path) = (root, worktreePath)
    checking = Task {
      let result = await Task.detached { () -> Result<MergePrecheck, Error> in
        do {
          return .success(try await GitMergeRunner(runner: WorktreeGit.runner).mergePrecheck(root, worktree: path))
        } catch {
          return .failure(error)
        }
      }.value
      guard !Task.isCancelled else { return }
      switch result {
      case .success(let check): phase = .ready(check)
      case .failure(let error): phase = .failedCheck("\(error)")
      }
    }
  }

  /// 合并: only the tip the checklist saw is merged (ShipService refuses as stale otherwise, and the sheet checks
  /// again).
  func merge() async {
    guard let ready, mergeable else { return }
    failure = nil
    note = nil
    phase = .merging(ready)
    var request: [String: JSONValue] = [
      "root": .string(root), "worktree": .string(worktreePath), "message": .string(""), "method": .string("squash"),
      "head": .string(ready.head),
    ]
    if let title, !title.isEmpty { request["title"] = .string(title) }
    let raw = JSONValue.object(request)
    let result = await Task.detached { await WorktreeGit.ship.shipToMain(raw) }.value
    switch result {
    case .refused(let reason, let message, _, _, let stale):
      if stale || reason == .conflicts {
        note = String(localized: "分支或基线在检查之后又变了，已重新检查")
        check()
        return
      }
      failure = message
      phase = .ready(ready)
    case .done(let commit, _, _, _, _, _):
      phase = .done(ready, MergeLines.resultLines(commit: commit, base: ready.base))
    }
  }
}

/// The sheet (Figma 05): title, branch → base, the checklist, the conflicted files, the footer's 取消 and the one
/// primary button (⌘↵).
struct MergeSheetView: View {
  let model: MergeSheetModel
  let close: () -> Void

  /// Conflicted files listed; the rest are counted.
  static let maxListedConflicts = 8

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      header
      VStack(alignment: .leading, spacing: 8) {
        checks
        conflictList
        if let note = model.note {
          Text(verbatim: note).font(.callout).foregroundStyle(.secondary)
        }
      }
      if let failure = model.failure {
        Label {
          Text(verbatim: failure)
        } icon: {
          Image(systemName: "xmark.circle")
        }
        .font(.callout)
        .foregroundStyle(.red)
      }
      footer
    }
    .padding(20)
    .frame(width: 440)
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(verbatim: String(localized: "合并到 \(model.shown?.base.nonEmpty ?? "…")"))
        .font(.headline)
      if let check = model.shown, !check.branch.isEmpty {
        HStack(spacing: 6) {
          Image(systemName: "arrow.triangle.branch")
          Text(verbatim: check.branch)
          Image(systemName: "arrow.right")
          Text(verbatim: check.base)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
      }
    }
  }

  @ViewBuilder
  private var checks: some View {
    switch model.phase {
    case .checking:
      Text("正在检查…").font(.callout).foregroundStyle(.secondary)
    case .failedCheck(let message):
      MergeLineView(line: MergeCheckLine(tone: .error, text: String(localized: "没能检查：\(message)")))
    case .done(_, let lines):
      ForEach(lines) { MergeLineView(line: $0) }
    case .ready(let check), .merging(let check):
      ForEach(MergeLines.checkLines(check)) { MergeLineView(line: $0) }
    }
  }

  @ViewBuilder
  private var conflictList: some View {
    let conflicts = model.conflicts
    if !conflicts.isEmpty {
      VStack(alignment: .leading, spacing: 4) {
        ForEach(conflicts.prefix(Self.maxListedConflicts), id: \.path) { conflict in
          HStack(spacing: 8) {
            Text(verbatim: conflict.path).font(.callout.monospaced()).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 8)
            Text(verbatim: GitHandoff.conflictReason(conflict.type, lang: WorktreeGit.lang))
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        if conflicts.count > Self.maxListedConflicts {
          Text(verbatim: String(localized: "还有 \(conflicts.count - Self.maxListedConflicts) 个文件"))
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      .padding(.leading, 24)
      .accessibilityElement(children: .contain)
      .accessibilityLabel(Text("冲突的文件"))
    }
  }

  private var footer: some View {
    HStack(spacing: 8) {
      if !model.conflicts.isEmpty, model.shown?.blocker == nil {
        Text("在终端里解决冲突后重新打开").font(.caption).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
      if !model.isDone && !model.settled {
        Button("取消", action: close)
          .keyboardShortcut(.cancelAction)
          .disabled(model.merging)
      }
      if model.settled {
        Button("关闭", action: close).keyboardShortcut(.cancelAction)
      } else if model.isDone {
        Button("完成", action: close)
          .keyboardShortcut(.return, modifiers: .command)
          .buttonStyle(.borderedProminent)
      } else if model.conflicts.isEmpty || model.shown?.blocker != nil {
        Button {
          Task { await model.merge() }
        } label: {
          if model.merging { Text("正在合并…") } else { Text("合并") }
        }
        .keyboardShortcut(.return, modifiers: .command)
        .buttonStyle(.borderedProminent)
        .disabled(!model.mergeable || model.merging)
      }
    }
  }
}

/// A checklist line: a mark by tone (never colour alone), the text, the meta on the right.
private struct MergeLineView: View {
  let line: MergeCheckLine

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      mark.frame(width: 16)
      Text(verbatim: line.text).font(.callout).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 8)
      if let meta = line.meta {
        Text(verbatim: meta).font(.callout.monospaced()).foregroundStyle(.secondary)
      }
    }
  }

  @ViewBuilder
  private var mark: some View {
    switch line.tone {
    case .ok: Image(systemName: "checkmark").foregroundStyle(.green)
    case .warn: Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
    case .working: StatusGlyph(status: .running)
    case .muted: Image(systemName: "minus").foregroundStyle(.secondary)
    case .error: Image(systemName: "xmark.circle").foregroundStyle(.red)
    }
  }
}

extension String {
  fileprivate var nonEmpty: String? { isEmpty ? nil : self }
}
