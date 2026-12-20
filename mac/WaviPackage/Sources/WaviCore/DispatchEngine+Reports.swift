// `DispatchEngine`'s reports (reports.ts): what wakes a dispatcher, the queue and its 3 s flush, delivery into the
// session's own channel or a GUI chat or typed in, and what waits under a session for 送进去 when delivery fails.
import Foundation
import WaviKit

extension DispatchEngine {
  // MARK: - Reports (reports.ts)

  /// Returns whether a browser handoff of this session ended (so the app drops its card).
  @discardableResult
  public func changed(
    _ id: String, _ previous: SessionState, _ next: SessionState, _ signal: Signal, at: Double? = nil,
    replayed: Bool = false
  ) -> Bool {
    // A live hook settles any bound from the daemon's journal replay; the app's own signals (.reattached, .launch,
    // .ptyExit) come before the replay and must leave it.
    if !replayed, case .event = signal { daemonReplayBounds[id] = nil }
    if case .event(.stop(let message, _)) = signal, let message, !message.isEmpty { messages[id] = message }
    if case .event(.promptSubmit) = signal, tells[id] != nil { tells[id] = nil }
    // A handoff ends with the user's own message, not with one Wavi put in (a report, a tell's answer: `[Wavi…`).
    var handoffEnded = false
    if case .event(.promptSubmit(let prompt)) = signal, handoffs[id] != nil, !prompt.hasPrefix("[Wavi") {
      handoffs[id] = nil
      handoffEnded = true
    }
    if next.phase == .exited, previous.phase != .exited { dropConfirms(of: id) }
    guard let session = directory.session(id), session.dispatchedBy != nil,
      let event = Dispatch.childEvent(prev: Self.view(previous), next: Self.view(next))
    else { return handoffEnded }
    // Its turn ended after it reported itself: the report said it all.
    if reported.remove(id) != nil, event == .done { return handoffEnded }
    // A replayed journal event at or before the daemon's last hook of this child was already reported there.
    if replayed, let bound = daemonReplayBounds[id], let at, at <= bound { return handoffEnded }
    queueReport(session, event)
    return handoffEnded
  }

  private static func view(_ state: SessionState) -> ChildView {
    ChildView(
      status: state.status, exited: state.phase == .exited || state.status == .exited, finishedAt: state.finishedAt)
  }

  /// Queues a report about `child` for its dispatcher: its own (`report`, with its text) or one of Wavi's.
  func queueReport(_ child: PersistedSession, _ event: ChildReport.Event, own: String? = nil) {
    guard let parentId = child.dispatchedBy, let agent = child.kind.agent else { return }
    let queue = queues[parentId] ?? .empty
    // The child's own report says more than Wavi could: a settle right after it does not replace it.
    if event != .report, queue.pending.contains(where: { $0.childId == child.id && $0.event == .report }) { return }
    let state = state(child.id)
    let now = clock.now
    let turn: Double? =
      switch event {
      case .report: now
      case .done: state?.finishedAt
      default: state?.statusSince ?? now
      }
    let report = ChildReport(
      childId: child.id, title: child.title, agent: agent, event: event,
      branch: child.dispatchSnapshot ? "" : directory.worktree(of: child.id)?.branch ?? "", model: child.dispatchModel,
      changes: nil, checks: nil, conflicts: nil, message: own, turn: turn)
    queues[parentId] = Dispatch.enqueueReport(queue, report, now: now)
    persist()
    schedule(parentId)
  }

  func schedule(_ parentId: String) {
    reportTimers.removeValue(forKey: parentId)?.cancel()
    switch Dispatch.takeDue(queues[parentId] ?? .empty, now: clock.now) {
    case .none: break
    case .wait(_, let ms):
      let clock = self.clock
      reportTimers[parentId] = Task { [weak self] in
        await clock.sleep(milliseconds: Int(ms.rounded(.up)) + 1)
        guard !Task.isCancelled else { return }
        self?.schedule(parentId)
      }
    case .send(let queue, let batch):
      queues[parentId] = queue
      persist()
      Task { [weak self] in await self?.flush(parentId, batch) }
    case .held(let queue):
      draftWaitingSince[parentId] = nil
      addHeld(parentId, queue.pending.map { .report($0) })
      var cleared = queue
      cleared.pending = []
      cleared.lastAt = nil
      queues[parentId] = cleared
      persist()
    }
  }

  /// The facts as they are now (the child's message, its diff), read when the batch goes out.
  private func complete(_ report: ChildReport) async -> ChildReport {
    guard let child = place(report.childId) else { return report }
    var full = report
    full.title = child.session.title
    let state = state(report.childId)
    switch report.event {
    case .report: break
    case .error: full.message = state?.currentAction ?? state?.lastReply ?? full.message
    default: full.message = messages[report.childId] ?? state?.lastReply ?? child.session.lastReply ?? full.message
    }
    let found = await changes(child)
    if found.text != "unknown" {
      full.changes = found.text
      childChanges[report.childId] = found.text
    }
    return full
  }

  private func stillRunning(_ parentId: String, _ batch: [ChildReport]) -> [String] {
    children(of: parentId).filter { kid in
      kid.worktree.archived == nil && !batch.contains { $0.childId == kid.session.id }
        && (state(kid.session.id).map { $0.status == .running || $0.phase == .starting } ?? false)
    }.map(\.session.title)
  }

  private func flush(_ parentId: String, _ batch: [ChildReport]) async {
    guard directory.session(parentId) != nil else { return }
    var full: [ChildReport] = []
    for report in batch { full.append(await complete(report)) }
    let text = Dispatch.reportText(full, running: stillRunning(parentId, full), lang: lang())
    // Taken before the report goes in: the turn it wakes can start before deliverTo returns.
    let sentAt = clock.now
    if await deliverTo(parentId, text) != .delivered {
      if deliverer.retriesDraft(parentId), deliverer.typing(in: parentId).draft,
        directory.session(parentId) != nil, !gone(parentId), state(parentId)?.phase == .ready
      {
        let since = draftWaitingSince[parentId] ?? sentAt
        draftWaitingSince[parentId] = since
        if sentAt - since >= 60_000 {
          draftWaitingSince[parentId] = nil
          dropFailedWake(parentId)
          addHeld(parentId, full.map { .report($0) })
        } else {
          requeueDraft(parentId, full)
        }
      } else {
        draftWaitingSince[parentId] = nil
        addHeld(parentId, full.map { .report($0) })
      }
    } else {
      draftWaitingSince[parentId] = nil
      if isLeader(parentId) { woken[parentId] = sentAt }
    }
  }

  private func dropFailedWake(_ parentId: String) {
    guard var queue = queues[parentId], !queue.sent.isEmpty else { return }
    queue.sent.removeLast()
    queues[parentId] = queue
  }

  /// A report that found the user's draft in the input line goes back to the dispatcher's queue and is tried again
  /// shortly, without counting the failed attempt as a wake.
  private func requeueDraft(_ parentId: String, _ reports: [ChildReport]) {
    var queue = queues[parentId] ?? .empty
    if !queue.sent.isEmpty { queue.sent.removeLast() }
    for report in reports
    where !queue.pending.contains(where: { $0.childId == report.childId && $0.event == report.event }) {
      queue.pending.append(report)
    }
    let retryMs = 500.0
    queue.lastAt = clock.now - (Double(DispatchLimits.debounceMs) - retryMs)
    queues[parentId] = queue
    persist()
    schedule(parentId)
  }

  /// A child's finished turn needs no notification of its own when its report goes into the dispatcher (PRD F21 回报 ·
  /// 不打扰人): the dispatcher is there and has a channel or the typed send (reports.ts `finishGoesToDispatcher`).
  public func finishGoesToDispatcher(_ id: String) -> Bool {
    guard let parentId = directory.session(id)?.dispatchedBy, let parent = directory.session(parentId),
      let agent = parent.kind.agent, !gone(parentId)
    else { return false }
    return Dispatch.reportChannel(of: agent) != .manual
  }

  /// A leader's turn that a delivered report woke ends quietly, like a child's (PRD F21 v1.198 · 交给用户): read already,
  /// no notification, badge or ⌘J. Not when the user sent a line there since (`lastSubmitIn`), nor for a turn that
  /// began before the report went in (the user's own, which read the report on the way). reports.ts `leaderTurnQuiet`.
  public func leaderTurnQuiet(_ id: String, turnStartedAt: Double?) -> Bool {
    guard let at = woken[id], isLeader(id) else { return false }
    if let submitted = deliverer.lastSubmitIn(id), submitted >= at {
      woken[id] = nil
      return false
    }
    guard let turnStartedAt, turnStartedAt >= at else { return false }
    woken[id] = nil
    return true
  }

  /// One message, delivered or held under that session for 送进去; true when it went in.
  @discardableResult
  public func deliverMessage(_ id: String, _ text: String, key: String, title: String) async -> Bool {
    if await deliverTo(id, text) == .delivered { return true }
    addHeld(id, [.message(key: key, title: title, text: text)])
    return false
  }

  /// Into an agent's session without the user's hand: its own channel, a GUI session's chat, or typed in when its
  /// vendor has none but exact status and nobody is typing there. Anything else means nothing was sent.
  private func deliverTo(_ id: String, _ text: String) async -> DeliverResult {
    guard let session = directory.session(id), let agent = session.kind.agent, !gone(id) else { return .noChannel }
    if session.gui { return await deliverer.guiDeliver(id, text) == true ? .delivered : .failed }
    switch Dispatch.reportChannel(of: agent) {
    case .manual: return .noChannel
    case .send:
      let typing = deliverer.typing(in: id)
      guard let state = state(id), state.phase == .ready,
        Dispatch.maySendNow(status: state.status, lastKeyAt: typing.lastKeyAt, draft: typing.draft, now: clock.now)
      else { return .noChannel }
      if let problem = await deliverer.submit(id, text, user: false) {
        // reports.ts `deliverTo`: the caller holds it for 送进去, which shows the reason when it fails again.
        FileHandle.standardError.write(Data("[dispatch] not typed into \(id): \(problem)\n".utf8))
        return .failed
      }
      return .delivered
    case .claudeInbox, .codexQueue, .piExtension:
      var fields: [(String, OrderedJSON)] = [("sessionId", .string(id)), ("agent", .string(agent.rawValue))]
      if let thread = session.agentSessionId { fields.append(("agentSessionId", .string(thread))) }
      fields.append(("text", .string(text)))
      let raw = OrderedJSON.object(JSONObject(fields))
      return await deliverer.channelDeliver(raw)
    }
  }

  func addHeld(_ id: String, _ items: [HeldItem]) {
    guard !items.isEmpty else { return }
    held[id, default: []] += items
    persist()
    reopenFinishes(items)
  }

  /// A report that could not go in waits for 送进去: the turn it is about is the user's to read after all
  /// (status/bridge.ts, `reopenFinish`).
  private func reopenFinishes(_ items: [HeldItem]) {
    for case .report(let report) in items { status.reopenFinish(report.childId) }
  }

  /// 送进去 under a session: what waits there, typed in (or into a GUI session's chat) as one message the user sent
  /// (reports.ts `sendHeld`). Why it did not go in (a dialog on screen refuses it, PRD §6.9), or nil.
  public func sendHeld(_ id: String) async -> String? {
    guard let items = held.removeValue(forKey: id), !items.isEmpty else { return nil }
    persist()
    var reports: [ChildReport] = []
    var texts: [String] = []
    for item in items {
      switch item {
      case .report(let report): reports.append(await complete(report))
      case .message(_, _, let text): texts.append(text)
      }
    }
    let lead = reports.isEmpty ? [] : [Dispatch.reportText(reports, running: stillRunning(id, reports), lang: lang())]
    let text = (lead + texts).joined(separator: "\n\n")
    var problem: String?
    if let reason = await deliverer.submit(id, text, user: true) {
      problem = reason
      held[id] = items + (held[id] ?? [])
      reopenFinishes(items)
    }
    persist()
    return problem
  }

  func armTimer(_ callId: String) {
    guard confirmTimers[callId] == nil else { return }
    let clock = self.clock
    confirmTimers[callId] = Task { [weak self] in
      await clock.sleep(milliseconds: DispatchLimits.confirmMs)
      guard !Task.isCancelled else { return }
      self?.decide([callId], .timeout)
    }
  }
}
