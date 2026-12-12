// The card beside a Worktree view row (PRD F17 v1.302, Figma 146B; Electron reference src/renderer/panels/worktree/
// WorktreeHoverCard.tsx and model.ts `worktreeCard`): the branch with its base and ahead / behind, every session in it
// (a click switches to it), what is uncommitted, the conflict lines, the PR and the path with a copy button. Sections
// without content are not drawn.
import SwiftUI
import WaviKit

/// The card's words (model.ts `worktreeCard`); the conflict lines and the PR come from their own services.
struct WorktreeCardText: Equatable {
  struct Session: Equatable {
    let id: String
    let status: SessionStatus
    let kind: AgentKind
    let title: String
    /// What it does now, else what it said last.
    let said: String
    let ago: String
  }

  struct Uncommitted: Equatable {
    /// `git status` failed: only the title is drawn.
    let unknown: Bool
    let title: String
    let diff: String
    let files: [String]
    let left: String
  }

  /// model.ts `CARD_FILES`.
  static let files = 5

  let name: String
  let note: String
  let counts: (ahead: Int, behind: Int)?
  let warnings: [String]
  let sessions: [Session]
  let uncommitted: Uncommitted?
  /// `~`-abbreviated; `gone` when the folder no longer exists (no copy button then).
  let path: (text: String, full: String, gone: Bool)

  static func == (a: Self, b: Self) -> Bool {
    a.name == b.name && a.note == b.note && a.counts?.ahead == b.counts?.ahead && a.counts?.behind == b.counts?.behind
      && a.warnings == b.warnings && a.sessions == b.sessions && a.uncommitted == b.uncommitted
      && a.path.full == b.path.full && a.path.gone == b.path.gone
  }

  /// `formatDiff`: `+N −M`, `?` when unreadable, '' when clean.
  static func diff(_ info: GitWorktreeInfo) -> String {
    guard let count = info.dirtyCount else { return "?" }
    return count > 0 || info.added > 0 || info.removed > 0 ? "+\(info.added) −\(info.removed)" : ""
  }

  /// `said`: per session id, its current action or last reply; `now` in seconds.
  static func of(
    _ row: WorktreeRow, said: (String) -> String, now: Double, home: String = NSHomeDirectory()
  ) -> WorktreeCardText {
    let info = row.info
    var note = ""
    if info.isMain {
      note = String(ui: "主目录")
    } else if info.rebasing != nil {
      note = String(ui: "变基中")
    } else if info.branch == nil {
      note = String(ui: "分离的 HEAD")
    } else if info.merged, let base = info.base {
      note = String(ui: "已合并到 \(base)")
    } else if let base = info.base {
      note = String(ui: "基于 \(base)")
    }
    var warnings: [String] = []
    if info.prunable != nil { warnings.append(String(ui: "文件夹已不在")) }
    if info.branch == nil, info.rebasing == nil, let count = info.unreachableCommits, count > 0 {
      warnings.append(String(ui: "\(count) 个提交不在任何分支上"))
    }
    var uncommitted: Uncommitted?
    if info.detailed {
      if info.dirtyCount == nil {
        uncommitted = Uncommitted(
          unknown: true, title: String(ui: "无法读取未提交的改动"), diff: "", files: [], left: "")
      } else if let count = info.dirtyCount, count > 0 {
        let files = Array(info.dirtyFiles.prefix(Self.files))
        let left = max(count, info.dirtyFiles.count) - files.count
        uncommitted = Uncommitted(
          unknown: false, title: String(ui: "未提交 \(count) 个文件"), diff: diff(info), files: files,
          left: left > 0 ? String(ui: "还有 \(left) 个") : "")
      }
    }
    let counts = info.base != nil ? info.ahead.flatMap { a in info.behind.map { (a, $0) } } : nil
    return WorktreeCardText(
      name: row.name, note: note, counts: counts, warnings: warnings,
      sessions: row.sessions.map {
        Session(
          id: $0.id, status: $0.status, kind: $0.kind, title: $0.title, said: said($0.id),
          ago: StatusRules.elapsed(now - $0.lastActivityAt / 1000))
      },
      uncommitted: uncommitted,
      path: (WorktreeRows.tildePath(row.openPath, home: home), row.openPath, info.prunable != nil))
  }
}

struct WorktreeCard: View {
  let card: WorktreeCardText
  let radar: [RadarDetailLine]
  let radarTone: RadarMark.Tone?
  let pr: PullRequestInfo?
  var open: (String) -> Void = { _ in }

  var body: some View {
    HoverCardFrame {
      HStack(spacing: 6) {
        Text(verbatim: card.name).font(.system(size: 12, weight: .medium).monospaced()).lineLimit(1)
        if !card.note.isEmpty { Text(verbatim: card.note).foregroundStyle(.tertiary).lineLimit(1) }
        Spacer(minLength: 8)
        if let counts = card.counts {
          Text(verbatim: "↑\(counts.ahead) ↓\(counts.behind)")
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.secondary)
            .fixedSize()
        }
      }
      ForEach(card.warnings, id: \.self) { Text(verbatim: $0).foregroundStyle(.secondary) }
      if !card.sessions.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(card.sessions, id: \.id) { session in
            Button {
              open(session.id)
            } label: {
              HStack(spacing: 6) {
                StatusGlyph(status: session.status, size: 11).frame(width: 14, height: 14)
                AgentMark(agent: AgentMarkKind(session.kind), size: 14)
                Text(verbatim: session.title).lineLimit(1).layoutPriority(1)
                if !session.said.isEmpty {
                  Text(verbatim: session.said).foregroundStyle(.tertiary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(verbatim: session.ago).font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize()
              }
              .contentShape(.rect)
            }
            .buttonStyle(.plain)
          }
        }
      }
      if let uncommitted = card.uncommitted {
        CardHairline()
        VStack(alignment: .leading, spacing: 5) {
          HStack(spacing: 6) {
            Text(verbatim: uncommitted.title)
            Spacer(minLength: 8)
            if !uncommitted.unknown, !uncommitted.diff.isEmpty {
              Text(verbatim: uncommitted.diff)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
            }
          }
          if !uncommitted.unknown {
            ForEach(uncommitted.files, id: \.self) { file in
              Text(verbatim: file)
                .font(.system(size: 11).monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            }
            if !uncommitted.left.isEmpty { Text(verbatim: uncommitted.left).foregroundStyle(.tertiary) }
          }
        }
      }
      if !radar.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(Array(radar.enumerated()), id: \.offset) { _, line in
            HStack(spacing: 6) {
              Image(systemName: radarTone == .conflict ? "exclamationmark.triangle.fill" : "arrow.down")
                .font(.system(size: 10))
                .foregroundStyle(radarTone == .conflict ? AnyShapeStyle(.red) : AnyShapeStyle(.orange))
              Text(verbatim: line.text)
              if !line.files.isEmpty {
                Text(verbatim: line.files)
                  .font(.system(size: 11).monospaced())
                  .foregroundStyle(.tertiary)
                  .lineLimit(1)
              }
            }
            .help(Text(verbatim: line.help))
          }
        }
      }
      if let pr {
        HStack(spacing: 6) {
          Image(systemName: "arrow.triangle.pull").font(.system(size: 11)).foregroundStyle(.secondary)
          Text(verbatim: "#\(pr.number)").monospacedDigit()
          if pr.state == .open || pr.state == .draft {
            if pr.checks.state == .passing { Image(systemName: "checkmark").foregroundStyle(.green) }
            if pr.checks.state == .failing { Image(systemName: "xmark").foregroundStyle(.red) }
          }
          Text(verbatim: words(pr)).foregroundStyle(.secondary).lineLimit(1)
        }
        .help(Text(verbatim: PullRequests.prDescription(pr, lang: AppLang.lang)))
      }
      CardHairline()
      HStack(spacing: 6) {
        Text(verbatim: card.path.text)
          .font(.system(size: 11).monospaced())
          .foregroundStyle(.secondary)
          .strikethrough(card.path.gone)
          .lineLimit(1)
          .truncationMode(.middle)
          .help(Text(verbatim: card.path.full))
        Spacer(minLength: 8)
        if !card.path.gone { CardCopyButton(text: card.path.full, help: "复制路径") }
      }
    }
  }

  /// `检查通过 3/3 · 草稿`: the checks while it is open or a draft, the state when it is not simply open.
  private func words(_ pr: PullRequestInfo) -> String {
    var parts: [String] = []
    if pr.state == .open || pr.state == .draft { parts.append(PullRequests.checksLabel(pr.checks, lang: AppLang.lang)) }
    if pr.state != .open { parts.append(PullRequests.prStateLabel(pr.state, lang: AppLang.lang)) }
    return parts.joined(separator: " · ")
  }
}
