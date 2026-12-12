// The cards of the Git graph (PRD F17 v1.310, Figma 146A; Electron reference src/renderer/panels/git/CommitHoverCard
// .tsx and BranchHoverCard.tsx). A commit's: subject, body, author with the agents that co-wrote it and the time, the
// short sha with a copy button and the parents, then the files it changed. The row's own data draws at once; body,
// co-authors and files come from one `git show` (GitGraphService.commitDetail, kept by sha) and fill in when it
// answers. A local branch's (not checked out in a worktree): its base with ahead / behind, and its upstream.
import SwiftUI
import WaviCore
import WaviKit

/// `git show` answers by root and sha (store.ts `readCommitDetail` / `cachedRead`): the newest `cacheMax` are kept,
/// the oldest dropped first; an unreadable answer (nil) is not kept, so the next hover asks git again.
@MainActor
enum CommitDetails {
  static let cacheMax = 200
  private static var cache: [String: GitCommitDetail] = [:]
  /// The cache's keys, oldest first.
  private static var order: [String] = []
  private static let service = GitGraphService(runner: WorktreeGit.runner)

  static func read(_ root: String, _ hash: String) async -> GitCommitDetail? {
    let key = "\(root)\u{0}\(hash)"
    if let kept = cache[key] { return kept }
    guard let value = await Task.detached(operation: { try? await service.commitDetail(root, hash: hash) }).value ?? nil
    else { return nil }
    if cache.updateValue(value, forKey: key) == nil { order.append(key) }
    while order.count > cacheMax { cache[order.removeFirst()] = nil }
    return value
  }

  #if DEBUG
    /// How many answers are kept, and whether one for `hash` is (GitBoardsCheck).
    static func kept(_ root: String, _ hash: String) -> (count: Int, has: Bool) {
      (cache.count, cache["\(root)\u{0}\(hash)"] != nil)
    }
  #endif

  static func branch(_ root: String, _ name: String) async -> GitBranchDetail? {
    await Task.detached { try? await service.branchDetail(root, branch: name) }.value ?? nil
  }
}

struct CommitCard: View {
  let commit: GitCommit
  let root: String
  /// Drawn as given (the check's pictures), without reading git.
  var given: GitCommitDetail??

  /// nil = reading; .some(nil) = unreadable.
  @State private var detail: GitCommitDetail??
  /// Read when the card opens: the year check does not tick while it is open.
  @State private var now = Date().timeIntervalSince1970

  var body: some View {
    let shown = given ?? detail
    HoverCardFrame {
      VStack(alignment: .leading, spacing: 6) {
        Text(verbatim: commit.subject)
          .font(.system(size: 13, weight: .semibold))
          .fixedSize(horizontal: false, vertical: true)
        if let body = shown??.body, !body.isEmpty {
          // At most 6 lines, the rest scrolls (PRD v1.311).
          ScrollView {
            Text(verbatim: body)
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, alignment: .leading)
              .fixedSize(horizontal: false, vertical: true)
          }
          .frame(maxHeight: 6 * 15)
          .fixedSize(horizontal: false, vertical: true)
        }
      }
      CardHairline()
      HStack(spacing: 6) {
        Text(verbatim: commit.author).lineLimit(1)
        ForEach(Array((shown??.coAuthors ?? []).enumerated()), id: \.offset) { _, person in
          let agent = GitCards.agentOfCoAuthor(name: person.name, email: person.email)
          Text(verbatim: "·").foregroundStyle(.tertiary)
          HStack(spacing: 4) {
            if let agent { AgentMark(agent: AgentMarkKind(.agent(agent)), size: 14) }
            Text("\(agent?.shortName ?? (person.name.isEmpty ? person.email : person.name)) 合写")
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
        Spacer(minLength: 8)
        Text(verbatim: GitCards.cardTime(commit.time, now: now))
          .font(.system(size: 11).monospacedDigit())
          .foregroundStyle(.tertiary)
          .fixedSize()
      }
      HStack(spacing: 6) {
        Text(verbatim: String(commit.hash.prefix(8)))
          .font(.system(size: 11).monospaced())
          .foregroundStyle(.secondary)
        CardCopyButton(text: commit.hash, help: "复制完整 SHA")
        Spacer(minLength: 8)
        if !commit.parents.isEmpty {
          Text("父提交").foregroundStyle(.tertiary)
          Text(verbatim: commit.parents.map { String($0.prefix(7)) }.joined(separator: " "))
            .font(.system(size: 11).monospaced())
            .foregroundStyle(.tertiary)
        }
      }
      if case .some(.none) = shown {
        CardHairline()
        Text("无法读取改动").foregroundStyle(.secondary)
      } else if let detail = shown ?? nil, detail.fileCount > 0 {
        CardHairline()
        CommitFiles(detail: detail)
      }
    }
    .task(id: commit.hash) {
      guard given == nil else { return }
      detail = .some(await CommitDetails.read(root, commit.hash))
    }
  }
}

/// 改动 N 个文件 with the totals, the first five files, 还有 N 个.
private struct CommitFiles: View {
  let detail: GitCommitDetail

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 6) {
        Text("改动 \(detail.fileCount) 个文件")
        Spacer(minLength: 8)
        Counts(added: detail.total.added, removed: detail.total.removed)
      }
      ForEach(detail.files, id: \.path) { file in
        HStack(spacing: 6) {
          Text(verbatim: file.path)
            .font(.system(size: 11).monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(Text(verbatim: file.path))
          Spacer(minLength: 8)
          if file.binary {
            Text("二进制").foregroundStyle(.tertiary)
          } else {
            Counts(added: file.added, removed: file.removed)
          }
        }
      }
      if detail.fileCount > detail.files.count {
        Text("还有 \(detail.fileCount - detail.files.count) 个").foregroundStyle(.tertiary)
      }
    }
  }
}

/// `+N −M`: green and red figures, the only colour on the card.
struct Counts: View {
  let added: Int
  let removed: Int

  var body: some View {
    HStack(spacing: 4) {
      Text(verbatim: "+\(added)").foregroundStyle(.green)
      Text(verbatim: "−\(removed)").foregroundStyle(.red)
    }
    .font(.system(size: 11).monospacedDigit())
    .fixedSize()
  }
}

/// A local branch not checked out in a worktree: 基于 <base> ↑N ↓N, its upstream, 没有 worktree.
struct BranchCard: View {
  let branch: String
  let root: String
  @State private var detail: GitBranchDetail?

  var body: some View {
    HoverCardFrame {
      HStack(spacing: 6) {
        Text(verbatim: branch).font(.system(size: 12).monospaced()).lineLimit(1)
        if let base = detail?.base { Text("基于 \(base)").foregroundStyle(.tertiary).fixedSize() }
        Spacer(minLength: 8)
        if let detail, detail.base != nil {
          Text(verbatim: "↑\(detail.ahead ?? 0) ↓\(detail.behind ?? 0)")
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.secondary)
        }
      }
      if let upstream = detail?.upstream {
        HStack(spacing: 6) {
          Text(upstream.gone ? "上游已删除" : "上游").foregroundStyle(.tertiary).fixedSize()
          Text(verbatim: upstream.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 8)
          if !upstream.gone {
            Text(verbatim: "↑\(upstream.ahead) ↓\(upstream.behind)")
              .font(.system(size: 11).monospacedDigit())
              .foregroundStyle(.secondary)
          }
        }
      }
      CardHairline()
      Text("没有 worktree").foregroundStyle(.secondary)
    }
    .task(id: branch) { detail = await CommitDetails.branch(root, branch) }
  }
}
