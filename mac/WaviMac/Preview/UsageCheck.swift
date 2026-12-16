// Debug builds only: `-WaviUsageCheck <out.json>` drives plan usage (PRD F11) inside the app on the preview workspace
// (`-WaviPreview`, a temp `-WaviProfile`) and quits (0 when every step passes). No account, vendor endpoint or real agent
// folder is read: the accounts answer from closures, the transcripts, the Codex rollout and the stats logs are samples
// in `<profile>/usage-check/`. Steps: the accounts' figures reach the model; a reading crossing 75 % posts the
// reminder; the toolbar meter shows the shown session's window; a Codex rollout and a Claude transcript named by hooks give the
// context, the plan usage and the token spend; a usage notification's click opens the 139J popover with both vendors,
// which then survives being closed and opened every few hundred milliseconds while its rows come and go;
// 恢复后发送“继续” is called off by typing, then types 继续 once the limit resets, refuses a second send while that one
// awaits its echo, and presses Enter only when a new 继续 shows (not one already on screen), and is kept on disk for the
// next run, which holds it until the session's agent is back; 设置 · 额度 lists both vendors
// with the logs' tokens; the 提醒 switch's value is written to settings.json. The settings section is put back.
#if DEBUG
  import AppKit
  import WaviCore
  import WaviKit

  @MainActor
  enum UsageCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    private static let hour = 3_600_000.0
    private static func now() -> Double { Date().timeIntervalSince1970 * 1000 }

    /// The accounts' answers (the pollers' fetch): Claude at 80 % of its 5-hour window, Codex at 12 %.
    private static func account(_ vendor: CliAgent) -> PollOutcome {
      let at = now()
      let windows =
        vendor == .claude
        ? [
          UsageWindow(minutes: 300, percent: 80, resetsAt: at + 2 * hour),
          UsageWindow(minutes: 10080, percent: 31, resetsAt: at + 50 * hour),
        ]
        : [
          UsageWindow(minutes: 300, percent: 12, resetsAt: at + 3 * hour),
          UsageWindow(minutes: 10080, percent: 44, resetsAt: at + 98 * hour),
        ]
      return .ok(usage: VendorUsage(vendor: vendor, windows: windows, at: at), plan: vendor == .claude ? "max" : "plus")
    }

    static func scheduleIfRequested(_ overlays: Overlays, _ defaults: UserDefaults = .standard) {
      guard let path = defaults.string(forKey: "WaviUsageCheck") else { return }
      let dir = NodePath.join(AppProfile.dir, "usage-check")
      try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
      let model = UsageModel.shared
      var posted: [StatusNotification] = []
      model.post = { posted.append($0) }
      model.statsService = UsageStatsService(
        dirs: StatsDirs.defaults(environment: ["TR_USAGE_STATS_HOME": dir], realHome: dir))
      // Before the window appears, so the preview's drawn figures are not used.
      let service = PlanUsageService(
        directory: AppProfile.dir, events: UsageModel.events(), now: { Date().timeIntervalSince1970 * 1000 },
        shell: nil,
        fetch: [
          .claude: { await MainActor.run { account(.claude) } }, .codex: { await MainActor.run { account(.codex) } },
        ])
      model.start(service)
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run(overlays, service: service, dir: dir, posted: { posted })
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    /// Waits up to `seconds` for `done`.
    private static func until(_ seconds: Double, _ done: () -> Bool) async -> Bool {
      let deadline = Date().addingTimeInterval(seconds)
      while !done() {
        if Date() > deadline { return false }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return true
    }

    private static func write(_ lines: [String], to path: String) {
      try? FileManager.default.createDirectory(
        atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
      try? (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    private static func iso(_ ms: Double) -> String {
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      return formatter.string(from: Date(timeIntervalSince1970: ms / 1000))
    }

    /// The popovers shown during the stress step, and those still set to animate.
    @MainActor
    private final class Shows {
      var all = 0
      var animating = 0
    }

    /// For 3 s Claude's rows come and go every 5–40 ms (the popover grows and shrinks) while the meter's popover is
    /// closed and opened again every 50–350 ms, so changes land while it opens, while it is shown and while it closes.
    /// Then the figures are put back and the popover opens once more with both vendors. Every reopening shows a popover;
    /// one shown set to animate fails the step even when the app lives: its resizes would run AppKit's blocking
    /// animation (StillPopovers).
    private static func stressPopover(_ model: UsageModel) async -> (pass: Bool, detail: String) {
      let shows = Shows()
      let observer = NotificationCenter.default.addObserver(
        forName: NSPopover.didShowNotification, object: nil, queue: nil
      ) { note in
        let animates = (note.object as? NSPopover)?.animates ?? true
        MainActor.assumeIsolated {
          shows.all += 1
          if animates { shows.animating += 1 }
        }
      }
      defer { NotificationCenter.default.removeObserver(observer) }
      let saved = model.usage
      let at = now()
      let lengths: [Double] = [300, 10080, 1440, 60]
      var changes = 0
      var reopened = 0
      var shown = true
      var toggleAt = Date().addingTimeInterval(0.2)
      let end = Date().addingTimeInterval(3)
      while Date() < end {
        let windows = (0..<Int.random(in: 1...4)).map {
          UsageWindow(
            minutes: lengths[$0], percent: Double.random(in: 0...100), resetsAt: at + Double($0 + 1) * hour)
        }
        model.showForCheck(VendorUsage(vendor: .claude, windows: windows, at: at))
        changes += 1
        if Date() >= toggleAt {
          shown.toggle()
          UsageProbe.setOpen?(shown)
          if shown { reopened += 1 }
          toggleAt = Date().addingTimeInterval(Double.random(in: 0.05...0.35))
        }
        try? await Task.sleep(for: .milliseconds(Int.random(in: 5...40)))
      }
      for usage in saved.values { model.showForCheck(usage) }
      UsageProbe.setOpen?(false)
      _ = await until(2) { !UsageProbe.popover }
      UsageProbe.popoverVendors = []
      UsageProbe.setOpen?(true)
      let open = await until(3) { UsageProbe.popover && UsageProbe.popoverVendors == ["claude", "codex"] }
      return (
        UsageProbe.setOpen != nil && reopened >= 4 && open && shows.all > reopened && shows.animating == 0,
        "\(changes) row changes, reopened \(reopened) times, \(shows.all) shown, \(shows.animating) set to animate; "
          + "open after \(open) vendors \(UsageProbe.popoverVendors)"
      )
    }

    private static func run(
      _ overlays: Overlays, service: PlanUsageService, dir: String, posted: () -> [StatusNotification]
    ) async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      let model = UsageModel.shared
      let lang = model.lang
      let store = UserDefaults.standard
      let savedSection = store.object(forKey: SettingsWindow.sectionKey)
      defer { store.set(savedSection, forKey: SettingsWindow.sectionKey) }

      // 1. The accounts answer.
      service.refresh(all: true)
      let answered = await until(5) {
        model.usage[.claude]?.windows.first?.percent == 80 && model.usage[.codex] != nil
          && model.accounts[.claude]?.plan == "max"
      }
      check(
        "accounts", answered,
        "claude \(model.usage[.claude]?.windows.map(\.percent) ?? []) plan \(model.accounts[.claude]?.plan ?? "-"), codex \(model.usage[.codex]?.windows.map(\.percent) ?? [])"
      )

      // 2. A session's reading at 80 % is kept and crosses 75 %: the reminder is posted (settings.json alerts.usage
      // defaults to on). The accounts' own answers above are only shown, as for vendors not in use yet.
      let start = now()
      service.reading(
        VendorUsage(
          vendor: .claude,
          windows: [
            UsageWindow(minutes: 300, percent: 80, resetsAt: start + 2 * hour),
            UsageWindow(minutes: 10080, percent: 31, resetsAt: start + 50 * hour),
          ], at: start))
      let reminded = await until(3) { posted().contains { $0.tag == UsageModel.noticeTag } }
      let reminder = posted().first { $0.tag == UsageModel.noticeTag }
      let expectedTitle = lang == .en ? "Claude usage (5 hours) at 80%" : "Claude 5 小时额度已用 80%"
      check(
        "reminder", reminded && reminder?.title == expectedTitle,
        "\(reminder.map { "\($0.title) — \($0.body)" } ?? "none")")

      // 3. The toolbar meter shows the shown session's (Claude's) most used window.
      let face = "80% " + (lang == .en ? "5 hours" : "5 小时")
      let shown = await until(5) { UsageProbe.face == face }
      check("meter", shown, "face \(UsageProbe.face ?? "none")")

      // 4. Hooks name a Codex rollout and a Claude transcript: context, plan usage and token spend come from them.
      let at = now()
      let rollout = NodePath.join(dir, ".codex", "sessions", "2026", "12", "10", "rollout-check.jsonl")
      write(
        [
          #"{"type":"session_meta","payload":{"id":"t","model_provider":"openai","cwd":"/w"}}"#,
          #"{"timestamp":"\#(iso(at))","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":120000},"last_token_usage":{"input_tokens":120000,"cached_input_tokens":0,"output_tokens":10,"total_tokens":120000},"model_context_window":258400},"rate_limits":{"primary":{"used_percent":30,"window_minutes":300,"resets_at":\#(Int((at + 3 * hour) / 1000))},"secondary":{"used_percent":44,"window_minutes":10080,"resets_at":\#(Int((at + 98 * hour) / 1000))}}}}"#,
        ], to: rollout)
      let transcript = NodePath.join(dir, ".claude", "projects", "-w", "check.jsonl")
      write(
        [
          #"{"type":"assistant","timestamp":"\#(iso(at))","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":1000,"output_tokens":200}}}"#
        ], to: transcript)
      let relay = HookRelay(
        endpoint: nil, lang: lang, rule: AutoCompactRule(enabled: true),
        dataDirs: AgentDataDirs(
          claudeProjects: [NodePath.join(dir, ".claude", "projects")], codexHome: NodePath.join(dir, ".codex")))
      relay.onSignal = { model.receive($0) }
      relay.attach("cookie")
      relay.attach("check-claude")
      func hook(_ session: String, _ agent: String, _ path: String) {
        let payload = JSONValue.object([
          "hook_event_name": .string("Stop"), "transcript_path": .string(path), "session_id": .string("t"),
        ])
        relay.handle(RelayedHook(sessionId: session, event: "Stop", agent: agent, payload: payload)) { _, _ in }
      }
      hook("cookie", "codex", rollout)
      hook("check-claude", "claude", transcript)
      let read = await until(4) {
        model.contexts["cookie"]?.usedTokens == 120_000
          && model.usage[.codex]?.windows.first { $0.minutes == 300 }?.percent == 30
      }
      let spend = await relay.spend(.claude, since: at - hour)
      check(
        "transcripts", read && spend.first?.tokens == 2000,
        "context \(model.contexts["cookie"].map { "\($0.usedTokens ?? -1)/\($0.windowTokens ?? -1)" } ?? "none"), codex 5h \(model.usage[.codex]?.windows.first?.percent ?? -1), claude spend \(spend.map(\.tokens))"
      )

      // 5. A usage notification's click opens the popover: the session's context over both vendors.
      overlays.notice = UsageModel.noticeTag
      let opened = await until(3) { UsageProbe.popover && !UsageProbe.popoverVendors.isEmpty }
      check(
        "popover", opened && UsageProbe.popoverVendors == ["claude", "codex"],
        "open \(UsageProbe.popover) vendors \(UsageProbe.popoverVendors)")
      let stress = await stressPopover(model)
      check("popover stress", stress.pass, stress.detail)

      // 6. 恢复后发送“继续”: a Claude session stopped by its rate limit, a weekly Opus limit used up for a second (a
      // window of its own: the 5-hour one above is held for its later period).
      let status = StatusStore()
      status.setBadge = { _ in }
      status.post = { _ in }
      status.track(
        "limit", state: SessionState(kind: .agent(.claude), now: now(), options: .init(status: .error, phase: .ready)),
        fallback: "")
      let savedScreen = model.screen
      let savedTiming = model.timing
      var writes: [String] = []
      model.status = status
      model.timing = ResumeTiming(marginMs: 300, freshWaitMs: 3000, pollMs: 200)
      model.io = { id in SendIO(write: { writes.append($0) }, readScreen: { model.screen(id) ?? "" }) }
      // A 继续 typed before is still on screen: it is not the paste's echo, which shows only once `echo` is set.
      var echo = false
      let prompt = LimitResume.prompt(lang)
      model.screen = { _ in "❯ \(prompt)\n⏺ You've hit your limit\n❯ " + (echo ? prompt : "") }
      model.receive(
        "limit", agent: .claude, .stopFailure(message: "You've hit your limit", reason: "rate_limit"))
      let resetsAt = now() + 1000
      service.reading(
        VendorUsage(
          vendor: .claude, windows: [UsageWindow(minutes: 10080, scope: "Opus", percent: 100, resetsAt: resetsAt)],
          at: now()))
      let stopped = await until(2) { model.limitStop("limit", now: now()) != nil }
      model.toggle("limit")
      let armed = model.armed["limit"] != nil
      TerminalInput.typed?("limit", "x")
      let calledOff = model.armed["limit"] == nil
      model.toggle("limit")
      // After the reset a fresh reading confirms the window is open again.
      _ = await until(2) { now() > resetsAt + 50 }
      service.reading(
        VendorUsage(
          vendor: .claude,
          windows: [UsageWindow(minutes: 10080, scope: "Opus", percent: 2, resetsAt: now() + 168 * hour)],
          at: now()))
      let pasted = await until(5) { writes.count == 1 }
      // While the paste awaits its echo another window is used up (a weekly Sonnet one: the Opus one's next period is
      // already kept, an earlier reset of it would be an old reading): the button asks for no second send.
      service.reading(
        VendorUsage(
          vendor: .claude,
          windows: [UsageWindow(minutes: 10080, scope: "Sonnet", percent: 100, resetsAt: now() + 60_000)], at: now()))
      let stoppedAgain = await until(2) { model.limitStop("limit", now: now()) != nil }
      model.toggle("limit")
      let refused = model.armed["limit"] == nil
      try? await Task.sleep(for: .milliseconds(400))
      let waited = writes.count == 1
      echo = true
      let sent = await until(5) { writes.count == 2 }
      let expected = ["\u{1b}[200~\(prompt)\u{1b}[201~", "\r"]
      check(
        "limit resume",
        stopped && armed && calledOff && pasted && stoppedAgain && refused && waited && sent && writes == expected,
        "stopped \(stopped) armed \(armed) typing cancels \(calledOff) pasted \(pasted) stopped again \(stoppedAgain) "
          + "second toggle refused \(refused) Enter waited for the new echo \(waited) writes \(writes.map { $0.debugDescription })"
      )
      if model.armed["limit"] != nil { model.toggle("limit") }

      // 6b. The send asked for is kept through ⌘Q: on disk with its StopFailure, read back by the next run, held
      // while the session's agent is not reattached yet, given up once it is no longer stopped.
      let keptPath = NodePath.join(AppProfile.dir, "limit-resume.json")
      status.track(
        "kept", state: SessionState(kind: .agent(.claude), now: now(), options: .init(status: .error, phase: .ready)),
        fallback: "")
      model.receive("kept", agent: .claude, .stopFailure(message: "You've hit your Opus limit", reason: "rate_limit"))
      service.reading(
        VendorUsage(
          vendor: .claude,
          windows: [UsageWindow(minutes: 10080, scope: "Opus", percent: 100, resetsAt: now() + 600_000)], at: now()))
      _ = await until(2) { model.limitStop("kept", now: now()) != nil }
      model.toggle("kept")
      let onDisk = (try? String(contentsOfFile: keptPath, encoding: .utf8)) ?? ""
      let relaunched = StatusStore()
      relaunched.setBadge = { _ in }
      relaunched.post = { _ in }
      relaunched.track(
        "kept", state: SessionState(kind: .agent(.claude), now: now(), options: .init(phase: .notStarted)),
        fallback: "")
      model.status = relaunched
      model.relaunchForCheck()
      let readBack = model.armed["kept"] != nil
      // Another session's hook reconciles the requests: this one's agent is not back yet, so it is kept.
      model.receive("other", agent: .claude, .sessionStart(agentSessionId: nil))
      let held = model.armed["kept"] != nil
      // Reattached, still stopped by the limit (its status put back as saved): kept; its agent gone: given up.
      relaunched.track(
        "kept", state: SessionState(kind: .agent(.claude), now: now(), options: .init(status: .error, phase: .ready)),
        fallback: "")
      model.receive("other", agent: .claude, .sessionStart(agentSessionId: nil))
      let stillArmed = model.armed["kept"] != nil
      relaunched.track(
        "kept", state: SessionState(kind: .agent(.claude), now: now(), options: .init(status: .exited, phase: .exited)),
        fallback: "")
      model.receive("other", agent: .claude, .sessionStart(agentSessionId: nil))
      let givenUp = model.armed["kept"] == nil
      let emptied = (try? String(contentsOfFile: keptPath, encoding: .utf8)) == "[]"
      check(
        "limit resume kept through a relaunch",
        onDisk.contains("\"session\":\"kept\"") && onDisk.contains("rate_limit") && readBack && held && stillArmed
          && givenUp && emptied,
        "file \(onDisk), read back \(readBack), held before the reattach \(held), kept while stopped \(stillArmed), "
          + "dropped once the agent exited \(givenUp), file emptied \(emptied)")
      model.status = nil
      model.io = nil
      model.screen = savedScreen
      model.timing = savedTiming

      // 7. 设置 · 额度: both plan vendors with the tokens of this period from the sample logs.
      store.set(SettingsSection.usage.rawValue, forKey: SettingsWindow.sectionKey)
      overlays.settings = true
      let listed = await until(10) {
        UsageProbe.pane.count == 2 && UsageProbe.pane.allSatisfy { !$0.hasSuffix("…") && !$0.hasSuffix(": ") }
      }
      let claudeRow = UsageProbe.pane.first { $0.hasPrefix("claude:") }
      check(
        "usage pane",
        listed && claudeRow != nil && claudeRow?.hasSuffix(": 0 token") == false
          && UsageProbe.pane.contains { $0.hasPrefix("codex:") },
        "rows \(UsageProbe.pane)")

      // 8. The 提醒 switch's value goes to settings.json.
      let file = NodePath.join(AppProfile.dir, "settings.json")
      let off = OrderedJSON.object(JSONObject([("alerts", .object(JSONObject([("usage", .bool(false))])))]))
      await SettingsFile.shared.update(off)
      let written = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
      let on = OrderedJSON.object(JSONObject([("alerts", .object(JSONObject([("usage", .bool(true))])))]))
      await SettingsFile.shared.update(on)
      check(
        "alerts setting", written.contains("\"usage\": false") && SettingsFile.shared.settings.usageAlerts,
        "settings.json alerts after off: \(written.contains("\"usage\": false"))")
      return results
    }
  }
#endif
