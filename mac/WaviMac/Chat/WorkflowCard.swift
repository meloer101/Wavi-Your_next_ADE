// A Claude workflow run in a GUI chat (src/renderer/gui/WorkflowCard.tsx, PRD F25, Figma 147L / 147M), drawn at its
// Workflow call. Before it runs the card is the ask: the phases its script declares, 拒绝 / 运行 (147L). While it
// runs: agents done of all, tokens, time and 停止; a row per phase (done / all) and the running phase's agents under it
// (147M). Once it ends: how it ended, the phases, the failed agents with their error, a failed run's error.
import SwiftUI
import WaviKit

/// Figma 147L: the run before it runs.
struct WorkflowAskCard: View {
  let ask: WorkflowAskState
  let answer: (Bool) -> Void

  var body: some View {
    WorkflowCardFrame {
      HStack(spacing: 8) {
        WorkflowMark()
        Text(verbatim: ask.name).fontWeight(.semibold)
        HStack(spacing: 4) {
          StatusGlyph(status: .waiting, size: 10)
          Text("等你确认").foregroundStyle(.secondary)
        }
        .font(.system(size: 12))
        Spacer(minLength: 0)
      }
      if !ask.phases.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(Array(ask.phases.enumerated()), id: \.offset) { index, phase in
            HStack(spacing: 8) {
              Text(verbatim: "\(index + 1)").foregroundStyle(.tertiary).monospacedDigit().frame(minWidth: 10)
              Text(verbatim: phase.title).fontWeight(.medium)
              if let detail = phase.detail, !detail.isEmpty {
                Text(verbatim: detail).foregroundStyle(.secondary).lineLimit(1)
              }
            }
          }
        }
      }
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        Button("拒绝") { answer(false) }
        Button("运行") { answer(true) }
          .buttonStyle(.borderedProminent)
      }
      .controlSize(.small)
      .disabled(ask.pending)
    }
  }
}

/// Figma 147M: the run as it goes, and how it ended.
struct WorkflowRunCard: View {
  let run: WorkflowRun
  let stop: () -> Void

  var body: some View {
    if run.isLive {
      TimelineView(.periodic(from: .now, by: 1)) { context in
        card(now: context.date.timeIntervalSince1970 * 1000)
      }
    } else {
      card(now: Date().timeIntervalSince1970 * 1000)
    }
  }

  private func card(now: Double) -> some View {
    let views = Workflows.phaseViews(run, now: now)
    let outcome = Workflows.outcome(run)
    let counts = Workflows.counts(run)
    let current = run.isLive ? Workflows.currentPhase(views) : nil
    return WorkflowCardFrame {
      HStack(spacing: 8) {
        if run.isLive && outcome != .paused {
          StatusGlyph(status: .running, size: 12)
        } else {
          WorkflowMark()
        }
        Text(verbatim: run.name).fontWeight(.semibold).lineLimit(1)
        if !run.isLive || outcome == .paused {
          HStack(spacing: 4) {
            StatusGlyph(status: Self.glyph(outcome), size: 10)
            Text(Self.title(outcome, failed: counts.failed))
          }
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
        }
        Text(verbatim: summary(counts: counts, now: now))
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .monospacedDigit()
          .lineLimit(1)
        Spacer(minLength: 0)
        if run.isLive, run.taskId != nil {
          Button("停止", action: stop).controlSize(.small)
        }
      }
      if run.status == .failed, let error = run.error {
        Text(verbatim: error).font(.system(size: 12)).foregroundStyle(.red).lineLimit(3)
      }
      if outcome == .paused {
        Text("等额度恢复后接着跑").font(.system(size: 12)).foregroundStyle(.secondary)
      }
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(views.enumerated()), id: \.offset) { index, phase in
          HStack(spacing: 8) {
            StatusGlyph(status: Self.glyph(phase.state), size: 11).frame(width: 14)
            Text(verbatim: phase.title)
              .fontWeight(.medium)
              .foregroundStyle(phase.state == .pending ? .secondary : .primary)
            Spacer(minLength: 0)
            Text(verbatim: phase.total > 0 ? "\(phase.done) / \(phase.total)" : "—")
              .font(.system(size: 12))
              .foregroundStyle(.secondary)
              .monospacedDigit()
          }
          // The phase that runs lists its agents; once ended only the failed ones stay.
          ForEach(
            Array(run.agents.filter { $0.phase == index && (phase == current || $0.state == .error) }.enumerated()),
            id: \.offset
          ) { _, agent in
            AgentRow(agent: agent, now: now, live: run.isLive)
          }
        }
      }
    }
  }

  /// 「5 / 9 · 184k tokens · 4 分 10 秒」: agents done of all, tokens, time.
  private func summary(counts: WorkflowCounts, now: Double) -> String {
    var parts: [String] = []
    if !run.agents.isEmpty { parts.append("\(counts.done) / \(run.agents.count)") }
    if let tokens = run.tokens { parts.append("\(Workflows.tokenLabel(tokens)) tokens") }
    if let ms = run.ms ?? run.startedAt.map({ now - $0 }) { parts.append(ChatTime.duration(ms)) }
    return parts.joined(separator: " · ")
  }

  static func glyph(_ state: WorkflowPhaseView.State) -> SessionStatus {
    switch state {
    case .pending, .paused: .idle
    case .running: .running
    case .done: .done
    case .error: .error
    case .stopped: .exited
    }
  }

  static func glyph(_ outcome: WorkflowOutcome) -> SessionStatus {
    switch outcome {
    case .running: .running
    case .paused: .idle
    case .completed: .done
    case .partlyFailed, .failed: .error
    case .stopped: .exited
    }
  }

  static func title(_ outcome: WorkflowOutcome, failed: Int) -> LocalizedStringResource {
    switch outcome {
    case .running: "运行中"
    case .paused: "已暂停"
    case .completed: "已完成"
    case .partlyFailed: "\(failed) 个出错"
    case .failed: "失败"
    case .stopped: "已停止"
    }
  }
}

/// An agent of the running phase (or a failed one): its state, label, then its error, model or time.
private struct AgentRow: View {
  let agent: WorkflowAgent
  let now: Double
  let live: Bool

  var body: some View {
    HStack(spacing: 8) {
      StatusGlyph(status: glyph, size: 10).frame(width: 14)
      Text(verbatim: agent.label).foregroundStyle(agent.state == .queued ? .secondary : .primary).lineLimit(1)
      Group {
        if let error = agent.error {
          Text(verbatim: error).foregroundStyle(.red).help(Text(verbatim: error))
        } else if agent.state == .queued {
          Text("排队")
        } else if let time {
          Text(verbatim: time)
        } else if let model = Subagents.claudeModelLabel(agent.model) {
          Text(verbatim: model)
        }
      }
      .font(.system(size: 12))
      .foregroundStyle(.tertiary)
      .lineLimit(1)
      Spacer(minLength: 0)
    }
    .font(.system(size: 12.5))
    .padding(.leading, 20)
  }

  private var glyph: SessionStatus {
    switch agent.state {
    case .queued: .idle
    case .running: .running
    case .done: .done
    case .error: .error
    case .stopped: .exited
    }
  }

  private var time: String? {
    if let ms = agent.ms { return ChatTime.duration(ms) }
    if let started = agent.startedAt, live { return ChatTime.duration(now - started) }
    return nil
  }
}

/// The workflow's mark (Figma 147L: an umbrella, as the mode menu's Ultracode).
private struct WorkflowMark: View {
  var body: some View {
    Image(systemName: "umbrella").font(.system(size: 13)).frame(width: 16)
  }
}

/// The card both share: a hairline box on the faintest fill.
private struct WorkflowCardFrame<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 10) { content }
      .chatBodyFont()
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.fill.quinary, in: .rect(cornerRadius: 10))
      .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
  }
}
