// `wavi schedule` / `wavi schedules` / `wavi unschedule` (PRD F24, schedules/agent-requests.ts): an agent asks for a
// 定时任务; the request waits under its session for 开始 (ScheduleConfirmBar, the session shows 等你处理 meanwhile) and
// 开始 makes the task through the 定时任务 service the window side already uses (Automation's ScheduleService, which
// checks 让 agent 建定时任务 again) — expiring in 7 days unless the user keeps it — while 拒绝 drops it. The agent is told
// either way. `schedules` / `unschedule` see and remove only the tasks the asking session made. The logic and texts
// are WaviKit's ScheduleRequests.
import SwiftUI
import WaviCore
import WaviKit

extension DispatchHub {
  /// 设置 · 自动化 · 让 agent 建定时任务.
  static var agentSchedulesOn: Bool { SettingsFile.shared.settings.schedules.agents }

  func scheduleRequest(
    _ caller: DispatchPlace, _ request: DispatchRequest, text: String, when: WaviWhen, title: String?, agent: CliAgent?
  ) async -> WaviResult {
    var repo: ScheduleRequests.RepoInfo?
    if agent != nil, Self.agentSchedulesOn {
      let root = caller.project.rootPath
      let roots = Set(store.file.projects.map(\.rootPath))
      let service = WorktreeCreateService(runner: WorktreeGit.runner, isProjectRoot: { roots.contains($0) })
      let info = try? await Task.detached { try await service.newSessionInfo(.string(root)) }.value
      repo =
        info.map { .init(repo: $0.repo, defaultBranch: $0.defaultBranch) } ?? .init(repo: false, defaultBranch: nil)
    }
    switch ScheduleRequests.plan(
      callId: request.callId, sessionId: caller.session.id, sessionTitle: caller.session.title,
      projectId: caller.project.id, text: text, when: when, title: title, agent: agent,
      agentsAllowed: Self.agentSchedulesOn, repo: repo, now: now(), zone: .current, lang: lang)
    {
    case .refused(let result):
      return result
    case .waits(let pending, let reply, let notice):
      scheduleRequests.append(pending)
      if !focused() { post(StatusNotification(title: notice.title, body: notice.body, tag: caller.session.id)) }
      return reply
    }
  }

  func unschedule(_ caller: DispatchPlace, id: String) async -> WaviResult {
    guard let service = automation?.scheduleService else {
      return .fail(.notFound, "No scheduled task of yours has that id (wavi schedules lists them).")
    }
    switch ScheduleRequests.removal(await service.list(), id: id, sessionId: caller.session.id) {
    case .failure(let refusal):
      return refusal.result
    case .success(let task):
      do {
        #if DEBUG
          if let fault = Self.scheduleFault { throw fault }
        #endif
        try await service.remove(task.id)
      } catch {
        // handler.ts: a request that throws answers `failed` with the error's message.
        return .fail(.failed, Self.reason(error))
      }
      if await service.list().contains(where: { $0.id == task.id }) {
        return .fail(.failed, "Wavi could not remove \"\(task.name)\"; it is still in Wavi's scheduled tasks.")
      }
      return ScheduleRequests.removed(task)
    }
  }

  #if DEBUG
    /// Checks only: the next schedule service call (unschedule's remove, 开始's create) throws this.
    static var scheduleFault: Error?
  #endif

  /// An error from the 定时任务 service as `wavi` prints it (the TS handlers throw 'bad schedule id').
  static func reason(_ error: Error) -> String {
    if (error as? ScheduleServiceError) == .badId { return "bad schedule id" }
    return (error as? LocalizedError)?.errorDescription ?? String(describing: error)
  }

  /// The tasks a session made, as the service has them now (`wavi schedules`).
  func schedulesList(_ caller: DispatchPlace) async -> WaviResult {
    let all = await automation?.scheduleService.list() ?? []
    return ScheduleRequests.list(all, sessionId: caller.session.id, zone: .current, lang: lang)
  }

  /// 开始 / 拒绝 on the bar: every request the session has waiting; then the agent hears what came of it.
  func decideSchedules(_ sessionId: String, go: Bool) async {
    let taken = scheduleRequests.filter { $0.sessionId == sessionId }
    guard let first = taken.first else { return }
    scheduleRequests.removeAll { $0.sessionId == sessionId }
    var made: [Schedule] = []
    var refused: [ScheduleRequests.NotKept] = []
    if go, let service = automation?.scheduleService {
      for r in taken {
        do {
          #if DEBUG
            if let fault = Self.scheduleFault { throw fault }
          #endif
          if let task = try await service.create(r.draft.json, createdBy: sessionId) {
            made.append(task)
          } else {
            refused.append(.init(name: r.draft.name))
          }
        } catch {
          refused.append(.init(name: r.draft.name, reason: Self.reason(error)))
        }
      }
    } else if go {
      refused = taken.map { .init(name: $0.draft.name, reason: "the scheduled tasks are not running in this Wavi") }
    }
    guard store.session(sessionId) != nil else { return }
    let text = ScheduleRequests.decisionText(
      go: go, made: made, refused: refused, count: taken.count, zone: .current, lang: lang)
    await deliverMessage(
      sessionId, text, key: "schedule:\(first.callId)", title: ScheduleRequests.taskWord(lang))
  }
}

/// 定时任务确认 (Figma 67J′, PRD F24; no native frame): an agent ran `wavi schedule`. Drawn as the dispatch confirm bar
/// (139M) is, under the same session: 想建 N 个定时任务, a row per request (name · time · 发给这个会话 / 每次开一个 X 会话 ·
/// the message's first line), when it would expire, 拒绝 and 开始 ⌘↵.
struct ScheduleConfirmBar: View {
  let session: String
  @Environment(DispatchHub.self) private var hub

  var body: some View {
    let pending = hub.scheduleRequests.filter { $0.sessionId == session }
    if let first = pending.first {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Image(systemName: "clock").font(.system(size: 13)).frame(width: 16)
          Text("想建 \(pending.count) 个定时任务").fontWeight(.semibold).lineLimit(1)
          Spacer(minLength: 8)
        }
        ForEach(pending, id: \.callId) { row($0) }
        HStack(spacing: 8) {
          Text("agent 建的 · \(ScheduleLabels.monthDay(first.expiresAt, zone: .current)) 到期")
            .foregroundStyle(.secondary)
          Spacer(minLength: 8)
          Button("拒绝") { Task { await hub.decideSchedules(session, go: false) } }
            .controlSize(.small)
          Button {
            Task { await hub.decideSchedules(session, go: true) }
          } label: {
            Text("开始")
          }
          .keyboardShortcut(.return, modifiers: .command)
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
          .accessibilityIdentifier("schedule-start")
        }
      }
      .font(.system(size: 13))
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .background(Color(nsColor: .quinarySystemFill), in: .rect(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("schedule-strip")
    }
  }

  private func row(_ r: ScheduleRequest) -> some View {
    let to: String =
      switch r.draft.action {
      case .send: String(ui: "发给这个会话")
      case .new(let a): String(ui: "每次开一个 \(a.agent.spec.label) 会话")
      }
    let firstLine = r.draft.prompt.jsSplit("\n").first { !$0.jsTrimmed.isEmpty } ?? ""
    return HStack(spacing: 8) {
      Color.clear.frame(width: 16, height: 1)
      Text(verbatim: r.draft.name).lineLimit(1)
      Text(verbatim: ScheduleLabels.timing(r.draft.timing, lang: hub.lang, zone: .current))
        .foregroundStyle(.secondary).lineLimit(1)
      Text(verbatim: to).foregroundStyle(.secondary).lineLimit(1)
      Text(verbatim: firstLine).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.tail)
      Spacer(minLength: 0)
    }
  }
}
