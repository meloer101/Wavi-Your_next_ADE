// Debug builds only: RemoteWindowsCheck's run with real agents (`-WaviRemoteAgents codex,dsh,…`): each one's GUI session
// is made, opened, talked to, asked for a permission, stopped and started again by the paired phone alone, reading only
// what the phone is sent (docs/prd/2026-12-22-design-phone-every-agent.md, 第 1 期验收 2 and 4). The prompts are short;
// they use the user's own accounts. With `-WaviRemoteFakes YES` each is a stand-in speaking its protocol
// (src/main/gui/fixtures), so every agent with a GUI is walked without being installed.
#if DEBUG
  import Foundation
  import WaviCore
  import WaviKit

  @MainActor
  enum RemoteAgentsCheck {
    static var agents: [CliAgent] {
      (UserDefaults.standard.string(forKey: "WaviRemoteAgents") ?? "").split(separator: ",")
        .compactMap { CliAgent(rawValue: String($0)) }
    }

    static var fakes: Bool { UserDefaults.standard.bool(forKey: "WaviRemoteFakes") }

    /// A stand-in under the name of each asked agent's GUI binary (Claude's is RemoteWindowsCheck's own).
    static func writeFakes(bin: String, node: String, fixtures: String) {
      guard fakes else { return }
      for agent in agents where agent != .claude {
        let script =
          switch agent {
          case .codex: "fake-codex.mjs"
          case .pi: "fake-pi.mjs"
          default: "fake-acp.mjs"
          }
        // DeepSeek Harness replays nothing when it resumes.
        let env = agent == .dsh ? "FAKE_ACP_RESUME_ONLY=1 " : ""
        let text = """
          #!/bin/sh
          if [ "$1" = "--version" ]; then echo "9.9.9"; exit 0; fi
          \(env)exec "\(node)" "\(fixtures)/\(script)" "$@"
          """
        for name in Set([agent.spec.binary, GuiAgents.guiBinary(agent, agentBinary: agent.spec.binary)]) {
          let path = NodePath.join(bin, name)
          try? text.write(toFile: path, atomically: true, encoding: .utf8)
          try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }
      }
    }

    static func run(
      _ agent: CliAgent, project: String, repo: String, phone: RemoteWindowsCheck.PhoneClient, guis: GuiSessions,
      check: (String, Bool, String) -> Void
    ) async {
      let name = agent.rawValue
      func texts(_ kind: String) -> [String] {
        phone.feed.items.compactMap(\.object).filter { $0["kind"] == .string(kind) }.compactMap { $0["text"]?.string }
      }
      func tail() -> String {
        "items \(phone.feed.items.count), last \(phone.feed.items.last?.stringify().prefix(300) ?? "none"), "
          + "failure \(phone.feed.last["failure"]?.string ?? "none")"
      }
      func open(_ id: String) async -> Bool {
        let page = await phone.request("watch", [("session", .string(id))])
        if let data = page.data?.object { phone.take(data, reset: true) }
        return page.ok
      }
      func send(_ id: String, _ text: String) async -> Bool {
        await phone.request("send", [("session", .string(id)), ("text", .string(text)), ("photos", .array([]))]).ok
      }
      func resting(_ id: String, _ seconds: Double) async -> Bool {
        await phone.waitForRow(id, seconds) {
          $0["status"] != .string("running") && $0["status"] != .string("needs_you")
        }
          != nil
      }

      let made = await phone.request(
        "new-session", [("project", .string(project)), ("workdir", .string("current")), ("agent", .string(name))])
      let id = made.data?.object?["session"]?.string ?? ""
      // As the phone: opened once the list has it.
      _ = await phone.waitForRow(id, 10) { _ in true }
      let opened = await open(id)
      let up = await RemoteWindowsCheck.waitFor(90) {
        phone.feed.last["starting"] == nil && (guis.session(id)?.running == true || phone.feed.last["failure"] != nil)
      }
      let started = opened && up && phone.feed.last["failure"] == nil
      check(
        "\(name): made and opened on the phone", started,
        "answer \(made.text.prefix(300)), phase \(guis.session(id).map { "\($0.phase)" } ?? "none"), "
          + "sent \(OrderedJSON.object(phone.feed.last).stringify().prefix(300)), \(tail())")
      guard started else { return }

      let word = "WAVI-\(name.uppercased())-OK"
      // Stopped mid-turn: its words were on the phone as they came.
      func stop(_ text: String) async {
        let before = phone.feed.items.count
        _ = await send(id, text)
        let busy = await RemoteWindowsCheck.waitFor(60) {
          phone.feed.items.count > before && phone.feed.last["live"]?.object?["kind"] == .string("text")
        }
        let stopped = await phone.request("interrupt", [("session", .string(id))]).ok
        let rests = await resting(id, 15)
        check(
          "\(name): a turn is stopped from the phone", busy && stopped && rests,
          "writing \(busy), rests \(rests), \(tail())")
      }

      if fakes {
        await stop("slow \(word)")
      } else {
        // Said, shown, written as it comes, ended.
        let long =
          "Do not use any tools. Write three sentences about the sea, then a last line that is exactly \(word)."
        let lives = phone.lives
        let sent = await send(id, long)
        let shown = await RemoteWindowsCheck.waitFor(20) { texts("user").contains { $0.contains(word) } }
        _ = await RemoteWindowsCheck.waitFor(75) {
          texts("text").contains { $0.contains(word) } || !texts("system").isEmpty
        }
        let answered = texts("text").contains { $0.contains(word) }
        let ended = await resting(id, 30)
        check(
          "\(name): a message and its reply reach the phone", sent && shown && answered && ended,
          "sent \(sent), shown \(shown), answered \(answered), ended \(ended), \(tail())")
        // No answer (an account without credit, a refused login): its own words are above, nothing after it can pass.
        guard answered else { return guis.close(id) }
        check("\(name): the reply is written piece by piece", phone.lives - lives >= 2, "\(phone.lives - lives) pushes")
      }

      // Left and opened again. (Two stand-ins drop the words a stop cut short.)
      _ = await phone.request("watch", [("session", .null)])
      let again = await open(id)
      check(
        "\(name): opened again, the conversation is there",
        again && texts("user").contains { $0.contains(word) }
          && (fakes || texts("text").contains { $0.contains(word) }),
        tail())

      // 会话设置: another value of the first picker that has one.
      let row = await phone.waitForRow(id, 5) { $0["settings"]?.object?["items"]?.array?.isEmpty == false }
      let pickers = row?["settings"]?.object?["items"]?.array?.compactMap(\.object) ?? []
      let picker =
        pickers.first { ($0["values"]?.array?.count ?? 0) > 1 && $0["kind"] != .string("permission") }
        ?? pickers.first { ($0["values"]?.array?.count ?? 0) > 1 }
      if let picker, let kind = picker["kind"]?.string, let current = picker["current"]?.string,
        let other = picker["values"]?.array?.compactMap({ $0.object?["value"]?.string }).first(where: { $0 != current })
      {
        func set(_ value: String) async -> Bool {
          let fields: [(String, OrderedJSON)] = [
            ("session", .string(id)), ("kind", .string(kind)), ("value", .string(value)),
          ]
          let ok = await phone.request("set-setting", fields).ok
          let taken = await phone.waitForRow(id, 20) { row in
            row["settings"]?.object?["items"]?.array?.contains {
              $0.object?["kind"] == .string(kind) && $0.object?["current"] == .string(value)
            } == true
          }
          return ok && taken != nil
        }
        let there = await set(other)
        let back = await set(current)
        check(
          "\(name): 会话设置 change from the phone", there && back, "\(kind) \(current) → \(other) \(there), back \(back)")
      } else {
        check("\(name): 会话设置 change from the phone", true, "nothing to pick: \(pickers.count) pickers")
      }

      // A permission, answered on the phone. An agent whose level never asks here just runs it.
      let file = "wavi-\(name).txt"
      _ = await send(id, fakes ? "bash write it" : "Run exactly this shell command and nothing else: touch ../\(file)")
      var asked = 0
      let path = NodePath.join((repo as NSString).deletingLastPathComponent, file)
      let end = Date().addingTimeInterval(120)
      while Date() < end {
        if let prompt = phone.lastPrompts.first(where: { $0.object?["sessionId"] == .string(id) }),
          let prompt = prompt.object?["id"]?.string
        {
          asked += 1
          _ = await phone.request("permission", [("prompt", .string(prompt)), ("decision", .string("allow-once"))])
          _ = await phone.waitForPromptGone(prompt, 10)
        } else if fakes ? asked > 0 : FileManager.default.fileExists(atPath: path) {
          break
        }
        try? await Task.sleep(for: .milliseconds(200))
      }
      let done = await resting(id, 60)
      let ran = fakes ? asked > 0 : FileManager.default.fileExists(atPath: path)
      check(
        "\(name): a command runs, its asks answered on the phone", ran && done, "asked \(asked), ran \(ran), \(tail())")

      if !fakes { await stop("Do not use any tools. Count from 1 to 400, one number per line.") }

      // Its agent ended: started again from the phone, on the same conversation.
      await guis.session(id)?.end()
      let restarted = await phone.request("restart", [("session", .string(id))]).ok
      let back = await RemoteWindowsCheck.waitFor(90) {
        guis.session(id)?.running == true && phone.feed.last["starting"] == nil
      }
      // A stand-in writes no transcript and replays a talk of its own; one that replays nothing keeps what was drawn.
      let keeps = !fakes || agent == .dsh
      let kept = await RemoteWindowsCheck.waitFor(20) { !keeps || texts("user").contains { $0.contains(word) } }
      check("\(name): started again from the phone, the conversation kept", restarted && back && kept, tail())
      _ = await phone.request("watch", [("session", .null)])
      guis.close(id)
    }
  }
#endif
