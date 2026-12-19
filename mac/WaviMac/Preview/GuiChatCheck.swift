// Debug builds only: `-WaviGuiChatCheck <out.json>` (with `-WaviProfile <dir>`) checks the GUI chat of ROADMAP N4 P12
// along its real code paths, with scripted agent states (GuiState folded from GuiEvents) and a fake backend in place
// of the agent, then quits (0 when every check passed):
// - an edited message's versions (‹ 2 / 2 ›), switching to the earlier one (read-only) and back; edit and rewind reach
//   the agent and put the message back in the composer;
// - folding thresholds at the transcript's line height; Markdown blocks and the highlighter's code colours;
// - a subagent's items under its call; the run row (the running call, or 思考中) and its clock;
// - Figma 153: a run's parts (what folds, what stands alone, the live group the run row sums up) and a thought's line;
// - the agent's newest task list at the transcript's foot while a task is left, back in its place once all are done, not
//   for a subagent's list, faded while an earlier message is edited (PRD v1.346).
// `-WaviGuiChatShots <dir>`: the Figma 147 and 153 frames this unit draws and the model / effort pickers' popovers
// (PRD F23 v1.362), off screen, light and dark. The run sets 界面语言 to
// 中文 (Figma 147's text) and puts the setting back before it quits.
#if DEBUG
  import AppKit
  import SwiftUI
  import WaviCore
  import WaviKit

  @MainActor
  enum GuiChatCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(_ defaults: UserDefaults = .standard) {
      guard let path = defaults.string(forKey: "WaviGuiChatCheck") else { return }
      let shots = defaults.string(forKey: "WaviGuiChatShots")
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        Task { @MainActor in
          // Figma 147's text is Chinese: the menu rows, run rows and clocks are checked as the 中文 UI draws them.
          var results = await CheckExit.inChinese {
            let results = await run()
            if let shots { await shoot(shots) }
            return results
          }
          results.append(Result(check: "the check ran to its end", pass: true, detail: ""))
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    /// The agent, as the chat reaches it: records what it is asked and answers as told.
    final class FakeBackend: ChatBackend {
      var sent: [String] = []
      var edits: [(String, String)] = []
      var rewinds: [(String, GuiRewindScope)] = []
      var choices: [RewindChoice] = [.both(files: 4), .conversation, .code(files: 4)]
      var redraws = 0
      var onRedraw: () -> Void = {}
      var picked: [String] = []
      var workflowAnswers: [(String, Bool)] = []
      var stoppedTasks: [String] = []

      var sendResult = GuiSendResult.ok(queued: false)
      func send(_ text: String, attachments: [String]) async -> GuiSendResult {
        sent.append(text)
        return sendResult
      }
      func stop() { picked.append("stop") }
      func choose(model: String) { picked.append("model \(model)") }
      func choose(effort: String) { picked.append("effort \(effort)") }
      func choose(mode: ModeChoice) { picked.append("mode \(mode.rawValue)") }
      func choose(fast: Bool) { picked.append("fast \(fast)") }
      func choose(ultracode: Bool) { picked.append("ultracode \(ultracode)") }
      func edit(_ id: String, text: String) async -> String? {
        edits.append((id, text))
        return nil
      }
      func rewindChoices(_ id: String) async -> [RewindChoice] { choices }
      func rewind(_ id: String, scope: GuiRewindScope) async -> String? {
        rewinds.append((id, scope))
        return nil
      }
      func redraw() {
        redraws += 1
        onRedraw()
      }
      var takesAnswers = true
      func answerWorkflow(_ id: String, allow: Bool) -> Bool {
        workflowAnswers.append((id, allow))
        return takesAnswers
      }
      func stopWorkflow(_ taskId: String) async -> Bool {
        stoppedTasks.append(taskId)
        return taskId != "stuck"
      }
      var switches: [String] = []
      func switchAgent(_ agent: CliAgent, model: String?) { switches.append("agent \(agent.rawValue) \(model ?? "-")") }
      func switchProject(worktreeId: String) { switches.append("project \(worktreeId)") }
      func models(of agent: CliAgent) async -> [PickOption] { [PickOption(value: "g-pro", label: "Gemini Pro")] }
    }

    static func user(_ id: String, _ text: String, at: Double = 1) -> ChatItem {
      .user(ChatUser(id: id, at: at, text: text, images: 0))
    }

    static func text(_ id: String, _ text: String, parent: String? = nil) -> ChatItem {
      .text(ChatText(id: id, at: 2, text: text, parent: parent))
    }

    static func tool(
      _ id: String, _ name: String, _ arg: String, _ state: ToolState = .ok, parent: String? = nil, at: Double = 3
    ) -> ChatItem {
      .tool(ChatTool(id: id, at: at, parent: parent, name: name, arg: arg, state: state))
    }

    static func blankChat() -> ChatSession {
      ChatSession(
        items: [], busy: false, picks: PicksState(model: "", effort: "", mode: .ask), models: [], efforts: [],
        contextUsed: 0)
    }

    /// Figma 159's turn: part 0 the calls (thinking, a group, a link paragraph, the diff, a console opened), part 1 the
    /// reply's Markdown (table, lists, quote, code, alerts, Insight).
    static func markdownChat(part: Int) -> ChatSession {
      let chat = blankChat()
      func read(_ id: String, _ arg: String) -> ChatItemState { .tool(ToolItemState(id: id, name: "Read", arg: arg)) }
      let output = """
         RUN  v3.2.4 acme-web
         ✓ server/auth/refresh.test.ts (7 tests) 182ms
         ✓ server/auth/session.test.ts (5 tests) 96ms
         Test Files  2 passed (2)
              Tests  12 passed (12)
        """
      var test = ToolItemState(id: "b2", name: "Bash", arg: "pnpm vitest run auth")
      test.output = output
      test.input = "pnpm vitest run auth"
      if part == 0 {
        chat.items = [
          .user(
            UserItemState(
              id: "u1", text: "刷新接口也改成读 cookie，改完跑一遍 auth 的测试",
              files: ["~/Downloads/auth-spec.pdf"], at: ChatSession.clock(14, 20))),
          .thinking(id: "k1", text: "token 现在存在 localStorage，refresh.ts 从 Authorization 头读。", seconds: 8),
          read("r1", "server/auth/session.ts"), .tool(ToolItemState(id: "g1", name: "Grep", arg: "SameSite")),
          read("r2", "docs/safari-itp.md"),
          .text(
            id: "t1",
            text: AgentText(
              "已把登录接口改成 **Set-Cookie**：`session.ts` 不再读 `localStorage`，刷新令牌由服务器写进 HttpOnly cookie，"
                + "属性照 [MDN · Set-Cookie](https://developer.mozilla.org/docs/Web/HTTP/Headers/Set-Cookie) 设置。"
                + "改动在 [wavi/app#212](https://github.com/wavi/app/pull/212) 里，预发环境 [staging.wavi.dev](https://staging.wavi.dev) 已经部署。"
            )),
          .tool(
            ToolItemState(
              id: "e1", name: "Edit", arg: "server/auth/refresh.ts",
              diff: GuiChatMap.diff(
                FileDiff(
                  path: "server/auth/refresh.ts",
                  hunks: [
                    DiffHunk(
                      oldStart: 12, newStart: 12,
                      lines: [
                        "   const token = sign(user.id)", "-  return { token }", "+  res.cookie('session', token, {",
                        "+    httpOnly: true, secure: true, sameSite: 'lax' })", "+  return { ok: true }",
                      ])
                  ], added: 3, removed: 1, truncated: false)))),
          .text(id: "t2", text: AgentText("改完了，跑一下 auth 的测试。")),
          .tool(test),
          .text(id: "t3", text: AgentText("12 个测试都过了。")),
        ]
        chat.openSteps = ["b2"]
        return chat
      }
      chat.items = [
        .user(UserItemState(id: "u1", text: "改了哪些？", at: ChatSession.clock(14, 22))),
        .text(
          id: "t4",
          text: AgentText(
            """
            改动如下：

            | 文件 | 改动 | 行数 |
            |---|---|--:|
            | `src/auth/session.ts` | 删掉 localStorage 的读写 | −38 |
            | `server/login.ts` | 登录时写 Set-Cookie | +24 |
            | `test/auth.test.ts` | 新增 3 个用例 | +51 |

            - 登录接口返回 Set-Cookie，响应体里不再带令牌
              - 属性是 HttpOnly、Secure、SameSite=Lax
            - 前端删掉 `localStorage` 的读写

            > Safari 在第三方上下文里默认拦截 cookie。这次登录是同站请求，不受影响。

            ```ts
            res.cookie('session', token, {
              httpOnly: true,
              sameSite: 'lax',
            })
            ```

            > [!NOTE]
            > 开发服务器要重启一次，新的 cookie 设置才会生效。

            > [!WARNING]
            > 旧版本 App 存的令牌会在下次启动时失效，用户需要重新登录。

            `★ Insight ─────────────────────────────────────`
            - HttpOnly cookie 让页面脚本读不到令牌，XSS 偷不走它；代价是要防 CSRF，所以配了 SameSite=Lax。
            - 刷新令牌在服务器端轮换，前端只看请求成不成功。
            `─────────────────────────────────────────────────`

            ## 接下来

            1. 跑 `npm test -- auth`
            2. 在 Safari 里登录一次，刷新页面后仍是登录状态
            3. 合并前跑一次 `npm run check`
            """), at: ChatSession.clock(14, 23)),
      ]
      return chat
    }

    private static func run() async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      await transcript(check)
      steps(check)
      composer(check)
      await workflow(check)
      await fixes(check)
      pictures(check)
      await welcome(check)
      tasks(check)
      return results
    }

    // MARK: - Transcript (commit 1)

    private static func transcript(_ check: (String, Bool, String) -> Void) async {
      // Versions: m2 was edited once (its earlier version `old2` with the reply under it).
      let chat = blankChat()
      let backend = FakeBackend()
      chat.backend = backend
      let map = GuiChatMap()
      var state = GuiState()
      state.apply([
        .items([
          GuiItemChange(index: 0, item: user("m1", "first")), GuiItemChange(index: 1, item: text("a1", "one")),
          GuiItemChange(index: 2, item: user("m2", "second")), GuiItemChange(index: 3, item: text("a2", "two")),
        ])
      ])
      let branches = [GuiBranch(messageId: "m2", older: [[user("old2", "second, first try"), text("oa", "earlier")]])]
      func apply() {
        map.apply(state, context: nil, failure: nil, catalog: nil, branches: branches, canEdit: true, to: chat)
      }
      backend.onRedraw = apply
      apply()
      check(
        "an edited message shows ‹ 2 / 2 › under it",
        chat.versions["m2"] == BranchSwitch(messageId: "m2", index: 1, count: 2) && chat.readOnly.isEmpty,
        "\(chat.versions)")
      chat.view("m2", 0, users: chat.userCount)
      let ids = chat.items.map(\.id)
      check(
        "‹ shows the earlier version in its place, read-only, its switch at 1 / 2",
        ids == ["m1", "a1", "old2", "oa"] && chat.readOnly == ["old2", "oa"]
          && chat.versions["old2"]?.index == 0 && backend.redraws == 1,
        "items \(ids), read-only \(chat.readOnly.sorted()), switches \(chat.versions)")
      chat.view("m2", 1, users: chat.userCount)
      check(
        "› goes back to the current version",
        chat.items.map(\.id) == ["m1", "a1", "m2", "a2"] && chat.readOnly.isEmpty,
        "items \(chat.items.map(\.id))")
      chat.view("m2", 0, users: chat.userCount)
      state.apply([.items([GuiItemChange(index: 4, item: user("m3", "third"))])])
      apply()
      check(
        "a new message draws the current versions again",
        chat.items.map(\.id) == ["m1", "a1", "m2", "a2", "m3"], "items \(chat.items.map(\.id))")

      // Edit and rewind go to the agent.
      chat.editing = "m1"
      let editReason = await chat.saveEdit("m1", text: "first, again")
      check(
        "编辑 sends the new text from that message and closes the box",
        editReason == nil && backend.edits.first.map { $0.0 == "m1" && $0.1 == "first, again" } == true
          && chat.editing == nil,
        "edits \(backend.edits), editing \(chat.editing ?? "none")")
      let choices = await backend.rewindChoices("m2")
      check(
        "回退 offers the conversation and the code with the files' count",
        choices.map(RewindMenu.title) == ["回退对话和代码", "只回退对话", "只回退代码"]
          && choices.compactMap(RewindMenu.files) == [4, 4],
        "\(choices)")
      chat.draft = DraftState()
      await chat.rewind("m2", scope: .conversation)
      check(
        "只回退对话 rewinds through the agent and puts the message back in the composer",
        backend.rewinds.first.map { $0.0 == "m2" && $0.1 == .conversation } == true && chat.draft.text == "second",
        "rewinds \(backend.rewinds), draft \(chat.draft.text)")
      chat.draft = DraftState()
      await chat.rewind("m2", scope: .code)
      check(
        "只回退代码 leaves the composer as it is", backend.rewinds.count == 2 && chat.draft.text.isEmpty,
        "draft \(chat.draft.text)")

      // Folding at the transcript's line height (14 pt on 20 pt lines).
      let line = Double(ChatSize.lineHeight(ChatSize.standard))
      check(
        "a message folds only when 3 lines or more hide past its 10 (20 pt lines)",
        line == 20 && !GuiFeed.foldsMessage(height: 12 * line, line: line, rows: GuiFeed.foldRows)
          && GuiFeed.foldsMessage(height: 13 * line, line: line, rows: GuiFeed.foldRows)
          && !GuiFeed.foldsMessage(height: 0, line: line, rows: GuiFeed.foldRows),
        "line \(line)")

      // Markdown blocks and code colours.
      let words = AgentText(
        "## Plan\n\n1. read\n2. **write**\n\n```swift\nlet x = \"a\"\n```\n\n| a | b |\n|---|--:|\n| 1 | 2 |")
      let kinds = words.blocks.map { block -> String in
        switch block {
        case .heading(let level, _): "h\(level)"
        case .paragraph: "p"
        case .code(let language, _, _): "code \(language ?? "")"
        case .list(let items): "list \(items.map(\.marker).joined(separator: ","))"
        case .quote: "quote"
        case .table(let header, let alignments, let rows):
          "table \(header.count)x\(rows.count) \(alignments.map(\.rawValue))"
        case .rule: "rule"
        case .callout(let kind, _): "callout \(kind.rawValue)"
        case .pictures(let pictures): "pictures \(pictures.count)"
        }
      }
      check(
        "the agent's words are drawn as Markdown blocks",
        kinds == ["h2", "list 1.,2.", "code swift", "table 2x1 [\"leading\", \"trailing\"]"], "\(kinds)")

      // PRD v1.351: callouts, the streamed Insight, diff line numbers, the transcript's rhythm, thinking's words.
      let callouts = AgentText("> [!WARNING]\n> 小心\n\n`★ Insight ─────`\n- 一\n`─────`").blocks.map {
        block -> String in
        if case .callout(let kind, let inner) = block { return "\(kind.rawValue) \(inner.count)" }
        return "other"
      }
      check(
        "GitHub alerts and ★ Insight blocks are callouts (v1.351)", callouts == ["warning 1", "insight 1"],
        "\(callouts)")
      var streaming = LiveMarkdown()
      let streamed = streaming.text("前面\n\n★ Insight ───\n- 一\n\n- 二\n")
      let lastIsInsight =
        streamed.blocks.last.map { if case .callout(.insight, _) = $0 { true } else { false } } ?? false
      check(
        "a streamed Insight block stays one callout across its blank lines",
        streamed.blocks.count == 2 && lastIsInsight,
        "\(streamed.blocks.count) blocks")
      let numbered = GuiChatMap.diff(
        FileDiff(
          path: "a.ts",
          hunks: [
            DiffHunk(oldStart: 12, newStart: 12, lines: [" a", "-b", "+c", "+d", "\\ No newline at end of file", " e"])
          ], added: 2,
          removed: 1, truncated: false))
      check(
        "a diff's lines carry their numbers (removed: the old file's)", numbered.numbers == [12, 13, 13, 14, nil, 15],
        "\(numbered.numbers)")
      check(
        "blocks are 32 around your messages, 20 between words and calls, 16 between two of a kind (157 A)",
        Rhythm.gap(.user, .words) == 32 && Rhythm.gap(.activity, .user) == 32 && Rhythm.gap(.words, .activity) == 20
          && Rhythm.gap(.activity, .activity) == 16 && Rhythm.gap(.words, .words) == 16, "")
      check(
        "thinking reads 思考了 N 秒, or 思考 without a time (157 ③ A)",
        StepSummary.thought(seconds: 8) == "思考了 8 秒" && StepSummary.thought(seconds: nil) == "思考",
        StepSummary.thought(seconds: 8))
      let thoughtHeight = { (text: String) in
        NSHostingView(rootView: ThoughtText(text: text).frame(width: 400)).fittingSize.height
      }
      check(
        "an opened thought ends at its last line: no blank lines after its words (157 ③ A)",
        thoughtHeight("\n先看 SameSite 的默认值\n\n\n  \n") == thoughtHeight("先看 SameSite 的默认值"),
        "\(thoughtHeight("\n先看 SameSite 的默认值\n\n\n  \n")) vs \(thoughtHeight("先看 SameSite 的默认值"))")
      let icons = Favicons.iconLinks(
        "<link rel=\"shortcut icon\" href=\"/f.png\"><link rel='stylesheet' href='x.css'><LINK REL=icon HREF=a.ico>")
      check("a page's icon links are read from its <link rel=icon> tags", icons == ["/f.png", "a.ico"], "\(icons)")
      let asked = [
        "https://github.com/a", "https://example.com:8443/x", "http://github.com/a", "https://localhost:3000/",
        "https://127.0.0.1/", "https://192.168.1.1/", "https://10.0.0.5/", "https://printer.local/",
        "https://intranet/",
        "https://[::1]/", "https://127.1/", "https://0x7f.0.0.1/", "https://017.0.0.1/", "https://8.8.8.8/",
        "https://xn--fiqs8s.xn--fiqz9s/",
      ].map { Favicons.site(of: URL(string: $0)!)?.0 ?? "-" }
      check(
        "only https links to public names are asked for an icon, with their port; no address literal in any spelling",
        asked == [
          "github.com", "example.com:8443", "-", "-", "-", "-", "-", "-", "-", "-", "-", "-", "-", "-",
          "xn--fiqs8s.xn--fiqz9s",
        ], "\(asked)")
      let lines = await CodeHighlighter.shared.lines("let x = \"a\"", language: "swift")
      let roles = (lines ?? []).flatMap { $0 }.compactMap { Highlight.role($0.kind)?.rawValue }
      let coloured = lines.map { CodeBlockView.attributed($0).runs.contains { $0.foregroundColor != nil } } ?? false
      check(
        "a code block is coloured by the highlighter in the terminal's colours",
        roles.contains("keyword") && roles.contains("string") && coloured,
        "roles \(roles)")

      // A subagent's items under its call; the run row.
      let nested = blankChat()
      let nestedMap = GuiChatMap()
      var running = GuiState()
      running.apply([
        .busy(true, at: 1000),
        .items([
          GuiItemChange(index: 0, item: user("u", "go")),
          GuiItemChange(index: 1, item: tool("ag", "Agent", "排查 Safari 下 cookie 被丢的原因", .running)),
          GuiItemChange(index: 2, item: tool("c1", "Grep", "SameSite", parent: "ag")),
          GuiItemChange(index: 3, item: tool("c2", "Read", "server/auth/cookie.ts", parent: "ag")),
          GuiItemChange(index: 4, item: tool("b", "Bash", "pnpm vitest run cookie", .running)),
        ]),
      ])
      nestedMap.apply(running, context: nil, failure: nil, catalog: nil, to: nested)
      let agent = nested.items.compactMap { item -> ToolItemState? in
        if case .tool(let tool) = item, tool.id == "ag" { tool } else { nil }
      }.first
      check(
        "a subagent's calls are under its row, not at the top",
        agent?.children.map(\.id) == ["c1", "c2"] && !nested.items.contains { $0.id == "c1" || $0.id == "c2" },
        "top \(nested.items.map(\.id)), under \(agent?.children.map(\.id) ?? [])")
      check(
        "the running call is in the run row, not drawn twice",
        nested.run == RunRowState(verb: "运行", name: "Bash", arg: "pnpm vitest run cookie", since: 1000)
          && !nested.items.contains { $0.id == "b" },
        "run \(String(describing: nested.run)), items \(nested.items.map(\.id))")
      running.apply([.items([GuiItemChange(index: 4, item: tool("b", "Bash", "pnpm vitest run cookie", .ok))])])
      nestedMap.apply(running, context: nil, failure: nil, catalog: nil, to: nested)
      check(
        "with nothing running the row reads 思考中, and the call is a row again",
        nested.run?.verb == nil && nested.run?.since == 1000 && nested.items.contains { $0.id == "b" },
        "run \(String(describing: nested.run))")
      running.apply([.live(GuiLive(kind: .text, text: "写"))])
      nestedMap.apply(running, context: nil, failure: nil, catalog: nil, to: nested)
      check("while the agent writes there is no run row", nested.run == nil, "\(String(describing: nested.run))")
      check(
        "the run clock and a subagent's time read as Figma 147F / 147H",
        GuiFeed.runClock(3400) == "3.4s" && ChatTime.duration(72_000) == "1 分 12 秒", GuiFeed.runClock(3400))
    }

    // MARK: - Steps (Figma 153)

    private static func steps(_ check: (String, Bool, String) -> Void) {
      func tool(_ id: String, _ name: String = "Read", state: ToolCallState = .ok, diff: Bool = false) -> ChatItemState
      {
        .tool(
          ToolItemState(
            id: id, name: name, arg: id, state: state,
            diff: diff ? FileDiffState(path: id, lines: ["+a"], added: 1, removed: 0) : nil))
      }
      func ids(_ parts: [StepPart]) -> String {
        parts.map { part in
          switch part {
          case .group(let calls): "[" + calls.map(\.id).joined(separator: " ") + "]"
          case .alone(let call): call.id
          }
        }
        .joined(separator: " ")
      }
      let think = ChatItemState.thinking(id: "t1", text: "", seconds: 3)
      let folded = ids(StepPart.of([think, tool("a"), tool("b", "Bash")], apart: []))
      check("calls and thinking between two texts fold into one group", folded == "[t1 a b]", folded)
      let edits = ids(
        StepPart.of(
          [tool("r"), tool("e", "Edit", diff: true), tool("x", "Edit", state: .error, diff: true), tool("b", "Bash")],
          apart: []))
      check(
        "an edit that went through stands alone; a failed one stays folded (model.ts stepParts)",
        edits == "[r] e [x b]", edits)
      let apart = ids(
        StepPart.of(
          [tool("a"), tool("s", "Agent"), tool("q", "AskUserQuestion"), tool("w", "Bash"), tool("c")], apart: ["w"]))
      check(
        "a subagent, a question and the call waiting on you split the run", apart == "[a] s q w [c]", apart)
      let tasks = ChatItemState.tool(
        ToolItemState(id: "t2", name: "TodoWrite", todos: [TodoState(text: "改", status: .completed)]))
      let todo = ChatItemState.tool(
        ToolItemState(id: "t1", name: "TodoWrite", todos: [TodoState(text: "找", status: .completed)]))
      let turns = [tool("a"), todo, .user(UserItemState(id: "u", text: "")), tool("b"), tasks]
      let shown = TranscriptBlock.taskList(in: turns, busy: true)
      let idle = TranscriptBlock.taskList(in: turns, busy: false)
      let noTasks = TranscriptBlock.taskList(
        in: [todo, .user(UserItemState(id: "u", text: "")), tool("b")], busy: true)
      let listed = ids(StepPart.of([tool("a"), todo, tool("b"), tasks], apart: [shown?.callID ?? ""]))
      check(
        "a running turn's last finished task list stands alone as its card; earlier ones, other turns' and idle fold",
        shown == ShownTasks(callID: "t2", list: [TodoState(text: "改", status: .completed)], atFoot: false)
          && idle == nil && noTasks == nil && listed == "[a t1 b] t2",
        "\(String(describing: shown)), \(String(describing: idle)), \(String(describing: noTasks)), \(listed)")
      let running = ids(StepPart.of([tool("r"), tool("e", "Edit", state: .running, diff: true)], apart: []))
      check("an edit still running stays in its group (the run row has it)", running == "[r e]", running)
      let live = StepPart.live(
        of: .steps(id: "r", calls: [tool("r"), tool("e", "Edit", diff: true), tool("b")]), apart: [])
      let none = StepPart.live(of: .steps(id: "r", calls: [tool("r"), tool("e", "Edit", diff: true)]), apart: [])
      check(
        "the live group is the run's last group; none when the run ends in an edit (153B)",
        live?.id == "group-b" && none == nil, "\(live?.id ?? "nil"), \(none?.id ?? "nil")")
      let words = StepSummary.counted([ToolItemState(id: "x", name: "Bash", arg: "xcodebuild")])
      check("the run row counts even one call (运行了 1 条命令)", words == "运行了 1 条命令", words)
      let lines = [
        StepSummary.firstLine("**Locating the welcome text**\n\nI need to find it."),
        StepSummary.firstLine("\n\n  ## 先找欢迎语\n然后改"), StepSummary.firstLine(" \n"),
        StepSummary.firstLine("- 先看 `foo.ts`"), StepSummary.firstLine("---\n1. 读文件"),
      ]
      check(
        "a thought's line is its first line without Markdown marks; none when it has no words (153D)",
        lines == ["Locating the welcome text", "先找欢迎语", nil, "先看 foo.ts", "读文件"], "\(lines)")
      let quiet = TranscriptBlock.blocks(of: [
        .text(id: "x1", text: AgentText("a")), .thinking(id: "q", text: " \n", seconds: 2),
        .text(id: "x2", text: AgentText("b")),
      ])
      check("a thought with no words holds no block (153D)", quiet.map(\.id) == ["x1", "x2"], "\(quiet.map(\.id))")
      let chat = blankChat()
      chat.toggleSteps([tool("a"), tool("b")])
      let grown = chat.opens([tool("t0", "TodoWrite"), tool("a"), tool("b"), tool("c")])
      chat.toggleSteps([tool("t0", "TodoWrite"), tool("a"), tool("b")])
      check(
        "a group you opened stays open when it grows or gains a first item; closing it forgets it",
        grown && chat.openSteps.isEmpty, "grown \(grown), left \(chat.openSteps)")
    }

    /// Figma 153's conversation: the welcome line found in two runs, the second still running.
    static func welcomeChat(running: Bool) -> ChatSession {
      let chat = blankChat()
      func bash(_ id: String, _ arg: String) -> ChatItemState { .tool(ToolItemState(id: id, name: "Bash", arg: arg)) }
      func read(_ id: String, _ arg: String) -> ChatItemState { .tool(ToolItemState(id: id, name: "Read", arg: arg)) }
      chat.items = [
        .user(UserItemState(id: "u", text: "欢迎语改成「开工吧」，中英文都改", at: ChatSession.clock(14, 20))),
        .text(id: "w1", text: AgentText("我先找一下欢迎语在哪里定义。")),
        .thinking(
          id: "k1",
          text:
            "欢迎语应该在 Localizable.xcstrings 里，先按英文原文搜。\n中文是「让我们在 <项目> 中开工吧」，键是中文，所以两种都搜一遍，看是代码里拼的还是目录里一整句。",
          seconds: 6),
        bash("b1", "grep -rn \"get to work\" mac/ --include=*.swift"),
        bash("b2", "sed -n 15640,15660p mac/WaviMac/Localizable.xcstrings"),
        bash("b3", "grep -rn \"中开工吧\" mac/ --include=*.swift"),
        read("r1", "mac/WaviMac/Chat/Composer.swift"),
        .thinking(id: "k2", text: "文案是 Composer 里的 WelcomeLine 拼出来的，看看谁在用它。", seconds: 4),
        bash("b4", "grep -rn \"WelcomeLine\" mac/ --include=*.swift"),
        read("r2", "mac/WaviMac/Session/SessionDetail.swift"),
        .thinking(id: "k3", text: "只改 Composer 里中英两处就够了。", seconds: 3),
        .text(id: "w2", text: AgentText("欢迎语在 Composer.swift 的 WelcomeLine 里拼出来，中英文各改一处，改完构建一遍。")),
      ]
      guard running else { return chat }
      chat.items += [
        .thinking(id: "k4", text: "先改 Composer 里的两处。", seconds: 2),
        .tool(
          ToolItemState(
            id: "e1", name: "Edit", arg: "mac/WaviMac/Chat/Composer.swift",
            diff: FileDiffState(
              path: "mac/WaviMac/Chat/Composer.swift",
              lines: [
                "   Text(\"让我们在 \\(project) 中\")", "-  Text(\"开工吧\").bold()", "+  Text(\"开工吧\")",
                "+    .fontWeight(.semibold)",
              ], added: 2, removed: 1))),
        read("r3", "mac/WaviMac/Localizable.xcstrings"),
        bash("b5", "grep -rn \"开工吧\" mac/WaviMac"),
      ]
      chat.busy = true
      chat.run = RunRowState(
        verb: "运行", name: "Bash", arg: "xcodebuild -scheme WaviMac -configuration Debug build",
        since: ChatSession.now() - 12_400)
      return chat
    }

    // MARK: - Composer (commit 2)

    static let commands = [
      GuiCommand(name: "review", description: "审查当前分支或一个 PR", argumentHint: "[PR 号]"),
      GuiCommand(name: "resume", description: "接着上一次的对话"),
      GuiCommand(name: "init", description: "写一份 CLAUDE.md"),
      GuiCommand(name: "release-notes", description: "从提交生成更新说明", argumentHint: "[版本]"),
      GuiCommand(name: "refactor-plan", description: "给大文件拆分出计划", kind: .skill),
    ]

    static let models = [
      PickOption(value: "default", label: "默认"), PickOption(value: "claude-opus-5-5", label: "Opus 5.5"),
      PickOption(value: "claude-opus-5", label: "Opus 5"), PickOption(value: "claude-sonnet-5-5", label: "Sonnet 5.5"),
      PickOption(value: "claude-opus-4-7", label: "Opus 4.7"),
      PickOption(value: "claude-haiku-5-5", label: "Haiku 5.5"),
    ]

    /// A key pressed in the composer's text view.
    @MainActor private static func press(_ view: NSTextView, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
      let characters = code == 36 ? "\r" : code == 48 ? "\t" : ""
      guard
        let event = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
          characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
      else { return }
      view.keyDown(with: event)
    }

    private static func composer(_ check: (String, Bool, String) -> Void) {
      // The `/` menu: what follows the slash filters it, 命令 then Skills, ↑↓ step in that order.
      let typed = GuiFeed.slashQuery("/re").map { GuiFeed.slashGroups(GuiChat.matchCommands(commands, $0)) } ?? []
      check(
        "/re lists the commands that match, then the skills",
        typed.map { $0.commands.map(\.name) } == [["review", "resume", "release-notes"], ["refactor-plan"]]
          && typed.map(\.start) == [0, 3] && typed.map(\.skills) == [false, true],
        "\(typed.map { ($0.skills, $0.commands.map(\.name)) })")
      check(
        "the menu shows only while a command is typed, and a pick leaves `/name `",
        GuiFeed.slashQuery("/re view") == nil && GuiFeed.slashQuery("re") == nil
          && GuiFeed.pickCommand(commands[0]) == "/review " && GuiFeed.stepIndex(3, 1, 4) == 0,
        "")

      // The editor's keys: the menu's keys go to the menu while it is open; ⇧⏎ goes on with a list; ⏎ in a fence.
      var sent = 0
      var menuKeys: [ComposerMenuKey] = []
      var open = true
      let view = ComposerTextView()
      view.actions = ComposerActions(
        send: { sent += 1 },
        menu: { key in
          guard open else { return false }
          menuKeys.append(key)
          return true
        }, markdown: true)
      view.string = "/re"
      press(view, 125)
      press(view, 126)
      press(view, 48)
      press(view, 53)
      press(view, 36)
      check(
        "while the `/` menu is open ↓ ↑ ⇥ ⎋ ⏎ are its keys, not the text's",
        menuKeys == [.down, .up, .pick, .close, .pick] && view.string == "/re" && sent == 0, "\(menuKeys)")
      open = false
      view.string = "- 改登录"
      view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
      press(view, 36, .shift)
      let bullet = view.string
      press(view, 36, .shift)
      let ended = view.string
      view.string = "1. 第一步"
      view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
      press(view, 36, .shift)
      check(
        "⇧⏎ in a list starts the next item; in an empty one the list ends",
        bullet == "- 改登录\n- " && ended == "- 改登录\n" && view.string == "1. 第一步\n2. ",
        "\(bullet.debugDescription) → \(ended.debugDescription), \(view.string.debugDescription)")
      view.string = "看这段：\n```ts\nconst a = 1"
      view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
      press(view, 36)
      let inFence = view.string
      let codeFont = view.textStorage?.attribute(.font, at: (inFence as NSString).length - 2, effectiveRange: nil)
      view.string = "改好了"
      view.setSelectedRange(NSRange(location: 3, length: 0))
      press(view, 36)
      check(
        "⏎ inside a code fence is a new line in the code font; outside it sends",
        inFence.hasSuffix("const a = 1\n") && (codeFont as? NSFont)?.isFixedPitch == true && sent == 1,
        "sent \(sent), font \(String(describing: (codeFont as? NSFont)?.fontName))")

      // PRD F23 v1.362: the model picker's tiles, one per family.
      let chat = blankChat()
      let backend = FakeBackend()
      chat.backend = backend
      chat.models = models
      chat.picks.model = "claude-opus-5-5"
      let tiles = ModelPick.tiles(chat, nil)
      let opus = tiles.first { $0.family.name == "Opus" }?.family.versions.map(GuiFeed.modelNumber) ?? []
      check(
        "the model picker has one tile per family, the version in use (else the newest) on it, ✓ on the one in use; "
          + "the family's versions newest first",
        tileRows(tiles) == ["默认", "Opus 5.5 ✓", "Sonnet 5.5", "Haiku 5.5"] && opus == ["5.5", "5", "4.7"],
        "\(tileRows(tiles)); Opus: \(opus)")
      ModelPick.choose(chat, nil, "claude-opus-4-7")
      let after = tileRows(ModelPick.tiles(chat, nil))
      check(
        "a version picked in the row goes to the agent, and its family's tile shows it",
        chat.picks.model == "claude-opus-4-7" && backend.picked == ["model claude-opus-4-7"]
          && after.contains("Opus 4.7 ✓"),
        "\(backend.picked), \(after)")

      // Figma 147J: 快速 and Ultracode from the agent's options, back to it through setConfig.
      var state = GuiState()
      state.apply([
        .config([
          GuiChat.permissionOption([.ask, .auto], .auto, lang: .zh), GuiChat.fastOption(true, lang: .zh),
          GuiChat.ultracodeOption(false, lang: .zh),
        ])
      ])
      GuiChatMap().apply(state, context: nil, failure: nil, catalog: nil, to: chat)
      chat.choose(ultracode: true)
      check(
        "快速 and Ultracode show as the agent has them and go back to it",
        chat.picks.fast == true && chat.picks.ultracode == true && backend.picked.last == "ultracode true",
        "fast \(String(describing: chat.picks.fast)), picked \(backend.picked)")

      // Figma 147G: the permission card has the change it asks for.
      let diff = Self.refreshDiff
      state.apply([
        .prompt(
          .permission(
            GuiPermissionPrompt(id: "p1", tool: "Edit", detail: "server/auth/refresh.ts", options: [], diff: diff)))
      ])
      GuiChatMap().apply(state, context: nil, failure: nil, catalog: nil, to: chat)
      check(
        "a permission to edit a file carries its diff for the card",
        chat.permissionFiles["p1"]?.map(\.path) == ["server/auth/refresh.ts"], "\(chat.permissionFiles)")

    }

    // MARK: - Workflow (commit 3)

    static let phases = [
      WorkflowPhase(title: "审查", detail: "安全 · 正确性 · 兼容性 · 测试，4 个 agent 并行"),
      WorkflowPhase(title: "核实", detail: "每个维度一个 agent 复核发现"), WorkflowPhase(title: "汇总", detail: "去重后按严重程度排序"),
    ]

    static func reviewRun(taskId: String = "t1", now: Double) -> WorkflowRun {
      let reviews = ["security", "correctness", "compat", "tests"].map {
        WorkflowAgent(label: "review:\($0)", phase: 0, state: .done, startedAt: now - 250_000, ms: 90_000)
      }
      let verifies = [
        WorkflowAgent(label: "verify:security", phase: 1, state: .done, startedAt: now - 140_000, ms: 60_000),
        WorkflowAgent(label: "verify:correctness", phase: 1, state: .running, startedAt: now - 70_000),
        WorkflowAgent(label: "verify:compat", phase: 1, state: .queued),
        WorkflowAgent(label: "verify:tests", phase: 1, state: .queued),
      ]
      return WorkflowRun(
        key: "wf_abcdef1", runId: "wf_abcdef1", toolUseId: "wf1", taskId: taskId, name: "review-auth-migration",
        status: .running, phases: phases, agents: reviews + verifies, tokens: 184_000, startedAt: now - 250_000)
    }

    private static func workflow(_ check: (String, Bool, String) -> Void) async {
      let chat = blankChat()
      let backend = FakeBackend()
      chat.backend = backend
      let map = GuiChatMap()
      var state = GuiState()
      let options = [
        GuiPermissionOption(id: "yes", label: "Yes", kind: .allowOnce),
        GuiPermissionOption(id: "no", label: "No", kind: .rejectOnce),
      ]
      state.apply([
        .items([
          GuiItemChange(index: 0, item: user("m1", "审一遍迁移")),
          GuiItemChange(index: 1, item: tool("wf1", "Workflow", "review-auth-migration", .running)),
        ]),
        .prompt(
          .permission(
            GuiPermissionPrompt(
              id: "p-wf", tool: "Workflow", detail: "", options: options,
              workflow: GuiWorkflowCall(name: "review-auth-migration", phases: phases)))),
      ])
      map.apply(state, context: nil, failure: nil, catalog: nil, to: chat)
      let blocks = chat.layout.blocks.map(\.id)
      check(
        "a Workflow's permission is asked on the card at its call, not over the composer",
        chat.workflowAsk?.toolId == "wf1" && chat.workflowAsk?.phases.count == 3 && blocks == ["m1", "wf1"]
          && GuiChatMap.workflowAsk(state.prompts, items: Array(state.items.prefix(1))) == nil,
        "ask \(String(describing: chat.workflowAsk)), blocks \(blocks)")
      chat.answerWorkflow(allow: true)
      chat.answerWorkflow(allow: true)
      map.apply(state, context: nil, failure: nil, catalog: nil, to: chat)
      check(
        "运行 answers once and the buttons wait while the answer goes",
        backend.workflowAnswers.map { "\($0.0) \($0.1)" } == ["p-wf true"] && chat.workflowAsk?.pending == true,
        "\(backend.workflowAnswers)")

      let now = ChatSession.now()
      state.apply([.promptDone(id: "p-wf")])
      map.apply(state, context: nil, failure: nil, catalog: nil, workflows: [reviewRun(now: now)], to: chat)
      let run = chat.workflows["wf1"]
      let views = run.map { Workflows.phaseViews($0, now: now) } ?? []
      check(
        "the run's card replaces the ask at its call, phases done of all",
        chat.workflowAsk == nil && run?.name == "review-auth-migration"
          && views.map { "\($0.title) \($0.done)/\($0.total)" } == ["审查 4/4", "核实 1/4", "汇总 0/0"],
        "\(views.map { "\($0.title) \($0.done)/\($0.total) \($0.state)" })")
      if let run { chat.stopWorkflow(run) }
      var stuck = reviewRun(taskId: "stuck", now: now)
      stuck.name = "stuck-run"
      chat.stopWorkflow(stuck)
      try? await Task.sleep(for: .milliseconds(100))
      check(
        "停止 stops the run's task; one that does not stop says so",
        backend.stoppedTasks == ["t1", "stuck"] && chat.notice?.contains("stuck-run") == true,
        "stopped \(backend.stoppedTasks), notice \(chat.notice ?? "nil")")

      // The sidebar row's second line follows the run (Status, no sidebar change).
      let status = StatusStore()
      status.lang = .zh
      status.track(
        "s", state: SessionState(kind: .agent(.claude), now: now, options: .init(status: .idle, lastActivityAt: now)),
        fallback: "")
      status.handle("s", .workflows([reviewRun(now: now)]))
      check(
        "the sidebar row reads the run's phase (workflow · 核实 1 / 4)",
        status.state("s")?.runLine == "workflow · 核实 1 / 4", status.state("s")?.runLine ?? "nil")
    }

    // MARK: - Review fixes

    private static func fixes(_ check: (String, Bool, String) -> Void) async {
      // Versions are read again after an edit at the end of the next turn, whatever its item count.
      var reads = BranchReads()
      let first = reads.started()
      reads.finished(first)
      let settled = !reads.due
      reads.edited()
      reads.observe(busy: false)
      let beforeTurn = reads.due
      reads.observe(busy: true)
      reads.observe(busy: false)
      let afterTurn = reads.due
      let again = reads.started()
      reads.finished(again)
      let read = !reads.due
      let during = reads.started()
      reads.rewound()
      reads.finished(during)
      check(
        "after an edit the versions are read when the next turn ends; a rewind during a read reads again",
        settled && !beforeTurn && afterTurn && read && reads.due,
        "settled \(settled), before \(beforeTurn), after \(afterTurn), read \(read), after rewind \(reads.due)")

      // A workflow answer that does not go frees the buttons and says so.
      let chat = blankChat()
      let backend = FakeBackend()
      backend.takesAnswers = false
      chat.backend = backend
      chat.workflowAsk = WorkflowAskState(id: "p", toolId: "wf", name: "review", phases: [])
      chat.answerWorkflow(allow: true)
      let options = [
        GuiPermissionOption(id: "always", label: "Always", kind: .allowAlways),
        GuiPermissionOption(id: "no", label: "No", kind: .rejectOnce),
      ]
      let permission = GuiPermissionPrompt(id: "p", tool: "Workflow", detail: "", options: options)
      check(
        "运行 not taken: the card's buttons work again and a notice says so; 运行 / 拒绝 find their options",
        chat.workflowAsk?.pending == false && chat.notice?.contains("review") == true
          && GuiChatMap.workflowOption(permission, allow: true) == "always"
          && GuiChatMap.workflowOption(permission, allow: false) == "no"
          && GuiChatMap.workflowOption(GuiPermissionPrompt(id: "q", tool: "", detail: "", options: []), allow: true)
            == nil,
        "pending \(String(describing: chat.workflowAsk?.pending)), notice \(chat.notice ?? "nil")")

      // The ask goes on a card only for the prompt shown, waiting at a top-level Workflow call.
      let ask = GuiPrompt.permission(
        GuiPermissionPrompt(
          id: "p-wf", tool: "Workflow", detail: "", options: options, workflow: GuiWorkflowCall(name: "w", phases: [])))
      let plain = GuiPrompt.permission(GuiPermissionPrompt(id: "p-b", tool: "Bash", detail: "ls", options: options))
      let workflowCall = [user("m", "go"), tool("wf", "Workflow", "w", .running)]
      let inSubagent = [
        user("m", "go"), tool("ag", "Agent", "x", .running), tool("wf2", "Workflow", "w", .running, parent: "ag"),
      ]
      let otherTool = [user("m", "go"), tool("b", "Bash", "ls", .running)]
      check(
        "a Workflow ask is drawn on its card only when it is the prompt shown and its call is a top-level Workflow",
        GuiChatMap.workflowAsk([ask], items: workflowCall)?.toolId == "wf"
          && GuiChatMap.workflowAsk([plain, ask], items: workflowCall) == nil
          && GuiChatMap.workflowAsk([ask], items: inSubagent) == nil
          && GuiChatMap.workflowAsk([ask], items: otherTool) == nil, "")

      // A 快速 switch the agent took away while its menu is open reads off, not a crash.
      let toggles = blankChat()
      toggles.picks.fast = true
      let fast = ComposerView.toggle(toggles, \.picks.fast, toggles.choose(fast:))
      let on = fast.wrappedValue
      toggles.picks.fast = nil
      check("a switch that went away reads off", on && !fast.wrappedValue, "")

      // A message sent while no turn runs is drawn at once, before the run row's turn (the agent echoes it only once it
      // takes it), carries the send motion, and gives way to the agent's copy; the queue still binds on echo.
      let sends = blankChat()
      let sendsBackend = FakeBackend()
      sends.backend = sendsBackend
      sends.items = [.user(UserItemState(id: "old", text: "继续"))]
      sends.draft.text = "继续"
      sends.send(from: CGPoint(x: 10, y: 10))
      let pendingId = sends.pendingSend?.user.id
      let drawnAtOnce = sends.layout.blocks.last.map { $0.id == pendingId && $0.isUser } ?? false
      sends.busy = true
      let runAfter = sends.layout.blocks.last?.id == pendingId
      sends.items += [.user(UserItemState(id: "gui-queued-1", text: "继续"))]
      let beforeQueue = sends.layout.blocks.map(\.id).suffix(2) == [pendingId ?? "", "gui-queued-1"]
      sends.items = [
        .user(UserItemState(id: "old", text: "继续")), .text(id: "a", text: AgentText("好")),
        .user(UserItemState(id: "new", text: "继续")),
      ]
      await Task.yield()
      check(
        "a sent message is drawn at once, before the run row and the queue, and gives way to the agent's copy",
        pendingId != nil && drawnAtOnce && runAfter && beforeQueue && sends.pendingSend == nil
          && sends.launch?.id == pendingId && !sends.layout.blocks.contains { $0.id == pendingId }
          && sendsBackend.sent == ["继续"] && sends.sends == 1,
        "pending \(pendingId ?? "nil"), at once \(drawnAtOnce), queue \(beforeQueue), left \(sends.pendingSend != nil)")

      // A message the agent keeps no copy of goes when the turn it started ends.
      let uncopied = blankChat()
      let uncopiedBackend = FakeBackend()
      uncopied.backend = uncopiedBackend
      uncopied.draft.text = "/compact"
      uncopied.send()
      uncopied.busy = true
      let keptWhileRunning = uncopied.pendingSend != nil
      uncopied.busy = false
      check(
        "a sent message the agent never echoes goes when its turn ends",
        keptWhileRunning && uncopied.pendingSend == nil && uncopied.layout.blocks.isEmpty,
        "kept \(keptWhileRunning), left \(uncopied.pendingSend != nil), blocks \(uncopied.layout.blocks.map(\.id))")

      // While a turn runs it joins the queue: nothing is drawn at once.
      let busySend = blankChat()
      let busySendBackend = FakeBackend()
      busySend.backend = busySendBackend
      busySend.busy = true
      busySend.draft.text = "下一步"
      busySend.send()
      check(
        "a message sent during a turn is not drawn at once",
        busySend.pendingSend == nil && busySend.layout.blocks.isEmpty, "")
      await Task.yield()
      check("…and still goes to the agent", busySendBackend.sent == ["下一步"], "\(busySendBackend.sent)")

      // A failed send takes the drawn message away and puts it back into the composer with its reason.
      let failing = blankChat()
      let failingBackend = FakeBackend()
      failingBackend.sendResult = .failed(reason: "没发出去")
      failing.backend = failingBackend
      failing.draft.text = "试试"
      failing.send()
      let shownBefore = failing.pendingSend != nil && !failing.isEmpty
      // The failed turn's busy on and off can reach the chat before the send's result.
      failing.busy = true
      failing.busy = false
      for _ in 0..<20 where failing.notice == nil { await Task.yield() }
      check(
        "a failed send goes back into the composer",
        shownBefore && failing.pendingSend == nil && failing.draft.text == "试试" && failing.notice == "没发出去",
        "draft \(failing.draft.text), notice \(failing.notice ?? "nil")")

      // Queued by the agent after all (its turn began before the chat knew): the queue draws it instead.
      let late = blankChat()
      let lateBackend = FakeBackend()
      lateBackend.sendResult = .ok(queued: true)
      late.backend = lateBackend
      late.draft.text = "排队"
      late.send()
      for _ in 0..<20 where late.pendingSend != nil { await Task.yield() }
      check("a send the agent queued is not drawn twice", late.pendingSend == nil && late.draft.isEmpty, "")

      // The run row's tool keeps its own items under it, not at the top.
      let rows = blankChat()
      var state = GuiState()
      state.apply([
        .items([
          GuiItemChange(index: 0, item: user("m", "go")),
          GuiItemChange(index: 1, item: tool("b", "Bash", "make", .running)),
          GuiItemChange(index: 2, item: text("out", "building", parent: "b")),
        ]),
        .busy(true, at: 1000),
      ])
      GuiChatMap().apply(state, context: nil, failure: nil, catalog: nil, to: rows)
      check(
        "the run row's call keeps its own items off the top level",
        rows.items.map(\.id) == ["m"] && rows.run?.name == "Bash", "items \(rows.items.map(\.id))")

      // Pictures are decoded off the main thread and kept: a thumbnail at its drawn size, nothing for a non-picture.
      let picture = (NSTemporaryDirectory() as NSString).appendingPathComponent("wavi-thumb-check.png")
      writePicture(picture)
      let thumb = await ChatImages.load(picture, points: 64)
      let text = (NSTemporaryDirectory() as NSString).appendingPathComponent("wavi-thumb-check.txt")
      try? "not a picture".write(toFile: text, atomically: true, encoding: .utf8)
      let none = await ChatImages.load(text, points: 64)
      check(
        "a thumbnail is decoded once at its drawn size and kept; a non-picture gives none",
        thumb.map { max($0.size.width, $0.size.height) <= 64 } == true
          && ChatImages.cached(picture, points: 64) === thumb && none == nil,
        "size \(String(describing: thumb?.size))")

      // The streamed reply: a fence still open is plain; finished paragraphs are kept, not parsed again.
      var live = LiveMarkdown()
      let opening = live.text("先看：\n\n```swift\nlet a")
      let closed = live.text("先看：\n\n```swift\nlet a = 1\n```\n")
      // No break inside the fence: only after the paragraph before it.
      let broken = "a\n\n```\nx\n\ny"
      let fenced = LiveMarkdown.lastBreak(broken)
      func codes(_ text: AgentText) -> [Bool] {
        text.blocks.compactMap { if case .code(_, _, let open) = $0 { open } else { nil } }
      }
      check(
        "a streamed fence is drawn plain while open and coloured once it closes",
        codes(opening) == [true] && codes(closed) == [false] && opening.blocks.count == 2 && closed.blocks.count == 2
          && fenced.map { String(broken[..<$0]) } == "a\n\n",
        "\(codes(opening)) → \(codes(closed))")
    }

    static let refreshDiff = FileDiff(
      path: "server/auth/refresh.ts",
      hunks: [
        DiffHunk(
          oldStart: 12, newStart: 12,
          lines: [
            "   const token = sign(user.id)", "-  return { token }", "+  res.cookie('session', token, {",
            "+    httpOnly: true, secure: true, sameSite: 'lax' })", "+  return { ok: true }",
          ])
      ], added: 3, removed: 1, truncated: false)

    // MARK: - Welcome (Figma 147K)

    /// A new session's chat with agents and projects to switch to (and a fake backend that records the switches).
    static func switchable(_ backend: FakeBackend) -> ChatSession {
      let chat = blankChat()
      chat.backend = backend
      chat.project = "acme-web"
      chat.projectId = "p1"
      chat.projectChoices = [
        GuiRetarget.ProjectChoice(projectId: "p1", name: "acme-web", worktreeId: "w1"),
        GuiRetarget.ProjectChoice(projectId: "p2", name: "terminal-reborn", worktreeId: "w2"),
      ]
      chat.models = models
      chat.picks = PicksState(model: "claude-opus-5-5", effort: "high", mode: .auto)
      chat.efforts = ["low", "medium", "high"]
      chat.modes = [.ask, .acceptEdits, .auto, .fullAccess, .plan]
      chat.agentChoices = [
        AgentChoice(agent: .claude, models: [], picked: nil, current: true),
        AgentChoice(
          agent: .codex,
          models: [PickOption(value: "gpt-a", label: "GPT A"), PickOption(value: "gpt-b", label: "GPT B")],
          picked: "gpt-b", current: false),
        AgentChoice(agent: .gemini, models: [], picked: nil, current: false),
        AgentChoice(agent: .amp, models: [], picked: nil, current: false, use: .needsAdapter("amp-acp")),
        AgentChoice(agent: .cursor, models: [], picked: nil, current: false, use: .notInstalled),
      ]
      return chat
    }

    /// A tile as the checks write it: the family, its version number, ✓ on the one in use.
    static func tileRows(_ tiles: [ModelTile]) -> [String] {
      tiles.map { tile in
        [tile.family.name, tile.shown.version.isEmpty ? nil : GuiFeed.modelNumber(tile.shown), tile.picked ? "✓" : nil]
          .compactMap { $0 }.joined(separator: " ")
      }
    }

    /// Figma 147K before the first message: the model picker lists the agents (dimmed the ones that cannot run as GUI
    /// here), each with its tiles; a model of another agent, or 默认 for one with none known, switches the session; the
    /// welcome line's project pop-up moves it. Once something is said neither switches.
    private static func welcome(_ check: (String, Bool, String) -> Void) async {
      let backend = FakeBackend()
      let chat = switchable(backend)
      let agents = ModelPick.agents(chat)
      let rows = agents.map { $0.agent.spec.label + ($0.use == .ready ? "" : " (off)") }
      let amp = agents.first { $0.agent == .amp }.flatMap(ModelPick.note) ?? ""
      check(
        "before the first message the model picker lists the agents, the ready ones first, then dimmed the one "
          + "waiting for its adapter and the one not installed",
        rows == ["Claude Code", "Codex", "Gemini CLI", "Amp (off)", "Cursor Agent (off)"] && amp.contains("amp-acp"),
        "\(rows), amp \(amp)")

      func choice(_ agent: CliAgent) -> AgentChoice? { agents.first { $0.agent == agent } }
      let codex = tileRows(ModelPick.tiles(chat, choice(.codex)))
      let claude = tileRows(ModelPick.tiles(chat, choice(.claude)))
      ModelPick.choose(chat, choice(.codex), "gpt-a")
      ModelPick.choose(chat, choice(.claude), "claude-haiku-5-5")
      let geminiBefore = tileRows(ModelPick.tiles(chat, choice(.gemini)))
      ModelPick.choose(chat, choice(.gemini), "")
      var gemini = choice(.gemini)
      gemini?.models = await chat.models(of: .gemini)
      let geminiAfter = tileRows(ModelPick.tiles(chat, gemini))
      check(
        "each agent's tiles are its models with ✓ on its pick; another agent's model switches the session, the "
          + "session's own model is picked as before, 默认 stands in until an agent's models are asked",
        codex == ["GPT A", "GPT B ✓"] && claude.contains("Opus 5.5 ✓") && geminiBefore == ["默认"]
          && geminiAfter == ["Gemini Pro"] && backend.switches == ["agent codex gpt-a", "agent gemini -"]
          && backend.picked.contains("model claude-haiku-5-5"),
        "codex \(codex), claude \(claude), gemini \(geminiBefore) → \(geminiAfter), switches \(backend.switches), "
          + "picked \(backend.picked)")

      let projects = WelcomeLine.menu(chat)
      let projectRows = projects.items.map { "\($0.title)\($0.state == .on ? " ✓" : "")" }
      projects.performActionForItem(at: 0)
      projects.performActionForItem(at: 1)
      check(
        "the welcome line's project pop-up lists the projects with ✓ on the session's; another one moves it",
        projectRows == ["acme-web ✓", "terminal-reborn"] && backend.switches.last == "project w2"
          && backend.switches.filter { $0.hasPrefix("project") }.count == 1,
        "\(projectRows), switches \(backend.switches)")

      chat.items = [.user(UserItemState(id: "u1", text: "开始", files: [], at: 1))]
      let before = backend.switches.count
      chat.switchAgent(.codex, model: nil)
      chat.switchProject(chat.projectChoices[1])
      let after = ModelPick.agents(chat).map(\.agent.spec.label)
      let lone = switchable(FakeBackend())
      lone.agentChoices = [AgentChoice(agent: .claude, models: [], picked: nil, current: true)]
      check(
        "once something is said (or with no other agent to run) the picker lists no agents and nothing switches",
        !chat.switchesAgent && after.isEmpty && backend.switches.count == before && !lone.switchesAgent,
        "menu \(after), switches \(backend.switches.count - before)")
    }

    // MARK: - Task list at the foot (PRD v1.346)

    static func todo(_ text: String, _ status: TodoState.Status) -> TodoState { TodoState(text: text, status: status) }

    static func taskItems(done: Bool) -> [ChatItemState] {
      let old = [todo("读代码", .completed)]
      let new = [
        todo("改 cookie 的写法", .completed), todo("跑测试", done ? .completed : .inProgress),
        todo("更新文档", done ? .completed : .pending),
      ]
      return [
        .user(UserItemState(id: "u", text: "把登录改成 cookie 会话", at: ChatSession.clock(14, 20))),
        .tool(ToolItemState(id: "td0", name: "TodoWrite", todos: old)),
        .tool(ToolItemState(id: "r1", name: "Read", arg: "server/auth/session.ts")),
        .tool(ToolItemState(id: "td1", name: "TodoWrite", todos: new)),
        .tool(ToolItemState(id: "e1", name: "Edit", arg: "server/auth/cookie.ts")),
        .text(id: "t1", text: AgentText("cookie 的写法改好了，接着跑测试。")),
        .tool(ToolItemState(id: "b1", name: "Bash", arg: "pnpm vitest run cookie", state: .ok)),
      ]
    }

    private static func tasks(_ check: (String, Bool, String) -> Void) {
      let open = blankChat()
      open.items = taskItems(done: false)
      open.busy = true
      let foot = open.layout.tasks
      check(
        "a task left: the newest list is at the transcript's foot, after the blocks that came later",
        foot?.atFoot == true && foot?.callID == "td1"
          && foot?.list.map(\.text) == ["改 cookie 的写法", "跑测试", "更新文档"],
        "foot \(String(describing: foot))")
      let done = blankChat()
      done.items = taskItems(done: true)
      done.busy = true
      let back = done.layout.tasks
      check(
        "every task done: nothing at the foot, the list is its card where it was written",
        back?.atFoot == false && back?.callID == "td1", "tasks \(String(describing: back))")
      let sub = blankChat()
      sub.items = [
        .user(UserItemState(id: "u", text: "查一下")),
        .tool(
          ToolItemState(
            id: "ag", name: "Agent", arg: "排查", state: .running,
            children: [.tool(ToolItemState(id: "s1", name: "TodoWrite", todos: [todo("子任务", .pending)]))])),
      ]
      sub.busy = true
      check(
        "a subagent's list is not at the foot", sub.layout.tasks == nil, "tasks \(String(describing: sub.layout.tasks))"
      )
      // Editing the message before the call fades the list (147C); editing one after it does not.
      let edited = blankChat()
      edited.items =
        taskItems(done: false) + [.user(UserItemState(id: "u2", text: "顺便改一下文档", at: ChatSession.clock(14, 30)))]
      let layout = edited.layout
      let at = { (id: String) in layout.blocks.firstIndex { $0.id == id } }
      let before = layout.footFaded(editingAt: at("u"))
      let after = layout.footFaded(editingAt: at("u2"))
      check(
        "the list at the foot fades while a message before its call is edited, not one after it",
        before && !after && !layout.footFaded(editingAt: nil), "before \(before), after \(after)")
    }

    // MARK: - Pictures

    /// Figma 147's chat column, 1160 × 900 as the frames crop it (the window without its sidebar): the transcript from
    /// the top, the composer floating 16 over the bottom.
    private struct Frame: View {
      let session: ChatSession
      var image: ImagePreviewState?
      var jump = false
      var prompt: PromptState?

      var body: some View {
        ZStack {
          VStack(spacing: 0) {
            TranscriptView(sessionID: "shot", session: session)
              .frame(width: 680)
              .padding(.top, 76)
            Spacer(minLength: 0)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
          // As SessionDetail: an overlay under the composer's safe-area inset, so in the middle of the chat above it
          // (76: the toolbar over the chat).
          .overlay {
            if session.isEmpty, session.project != nil { WelcomeLine(session: session).padding(.top, 76) }
          }
          .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
              if jump { JumpToLatest {} }
              if let prompt { PromptCard(sessionID: "shot", prompt: prompt, agent: .claude) }
              ComposerView(sessionID: "shot", agent: .claude)
            }
            .frame(width: 680)
            .padding(.bottom, 16)
          }
          if image != nil { ImagePreviewView(state: .constant(image)) }
        }
        .frame(width: 1160, height: 900)
        .background(Color(nsColor: .windowBackgroundColor))
      }
    }

    private static func shoot(_ dir: String) async {
      ChatActions.shown = true
      defer { ChatActions.shown = false }
      // 147A: the hover actions and ‹ 2 / 2 › under your message.
      let a = ChatSession.preview()["cookie"]!
      a.versions = ["u1": BranchSwitch(messageId: "u1", index: 1, count: 2)]
      a.canEdit = true
      draw(dir, "147A", Frame(session: a), a)
      // 147C: editing it in place.
      let c = ChatSession.preview()["cookie"]!
      c.canEdit = true
      c.busy = false
      c.editing = "u1"
      draw(dir, "147C", Frame(session: c), c)
      // 147E: the image preview.
      let picture = (NSTemporaryDirectory() as NSString).appendingPathComponent("login.png")
      writePicture(picture)
      // Decoded before the frame is drawn: the snapshot is taken inside this task, before the view's own load lands.
      _ = await ChatImages.load(picture)
      let e = ChatSession.preview()["cookie"]!
      draw(dir, "147E", Frame(session: e, image: ImagePreviewState(paths: [picture, picture], index: 0)), e)
      // 151A: pictures in the transcript: yours (a 64 square), a screenshot tool's and the words' own (120 high).
      // Decoded at the sizes the thumbnails ask for (yours 64, the natural ones up to 560) before the frame is drawn.
      _ = await ChatImages.load(picture, points: 64)
      _ = await ChatImages.load(picture, points: Thumbnail.maxNaturalWidth)
      let pics = ChatSession.preview()["cookie"]!
      var screenshot = ToolItemState(id: "sc", name: "Screenshot", arg: "localhost:3000/login")
      screenshot.images = [picture]
      pics.items =
        Array(pics.items.prefix(2)) + [
          .user(UserItemState(id: "u1", text: "Safari 里登录按钮被挤到下面了", files: [picture], at: ChatSession.clock(14, 20))),
          .text(id: "p1", text: AgentText("改好了，现在的登录页：")),
          .tool(screenshot),
          .text(id: "p2", text: AgentText("改之前是这样：", images: [picture, picture])),
        ]
      pics.versions = ["u1": BranchSwitch(messageId: "u1", index: 1, count: 2)]
      pics.canEdit = true
      draw(dir, "151A", Frame(session: pics), pics)
      // 147F: a long message folded, the run row, 回到最新.
      let f = ChatSession.preview()["cookie"]!
      let long = (["把登录改成 cookie 会话，要求："] + (1...12).map { "\($0). 第 \($0) 条要求" }).joined(separator: "\n")
      f.items =
        Array(f.items.prefix(11)) + [
          .user(UserItemState(id: "u2", text: long, files: [], at: ChatSession.clock(14, 21))),
          .tool(ToolItemState(id: "r8", name: "Read", arg: "server/auth/session.ts")),
          .tool(ToolItemState(id: "e2", name: "Edit", arg: "server/auth/refresh.ts")),
        ]
      f.run = RunRowState(since: ChatSession.now() - 3400)
      draw(dir, "147F", Frame(session: f, jump: true), f)
      // 147H: a subagent's row opened, 思考了 8s.
      let h = ChatSession.preview()["cookie"]!
      h.items =
        Array(h.items.prefix(14)) + [
          .thinking(id: "k1", text: "先看 SameSite 的默认值", seconds: 8),
          .tool(
            ToolItemState(
              id: "ag", name: "Agent", arg: "排查 Safari 下 cookie 被丢的原因", state: .running,
              children: [
                .tool(ToolItemState(id: "s1", name: "Grep", arg: "SameSite")),
                .tool(ToolItemState(id: "s2", name: "Read", arg: "server/auth/cookie.ts")),
                .tool(ToolItemState(id: "s3", name: "Read", arg: "docs/safari-itp.md")),
                .tool(ToolItemState(id: "s4", name: "Bash", arg: "pnpm vitest run cookie", state: .running)),
              ], at: ChatSession.now() - 72_000)),
          .text(id: "t9", text: AgentText("子 agent 还在跑测试，先等它的结论再动 cookie 的写法。")),
        ]
      h.run = RunRowState(since: ChatSession.now() - 800)
      draw(dir, "147H", Frame(session: h), h)
      // 153B: the run before the agent's words folded, the edit with its diff, the live group in the run row.
      let live = welcomeChat(running: true)
      draw(dir, "153B", Frame(session: live), live)
      // 153D: the first run opened, its first thought opened to all it says.
      let opened = welcomeChat(running: false)
      opened.openSteps = ["k1"]
      opened.openThoughts = ["k1"]
      draw(dir, "153D", Frame(session: opened), opened)
      // 159: the agent's words and calls as the author chose them (Figma 159 `2595:52720`). The links' icons are asked
      // for first and given a few seconds (from disk after the first run).
      for site in ["https://developer.mozilla.org/docs", "https://github.com/wavi/app"] {
        _ = Favicons.shared.icon(for: URL(string: site)!, side: 14)
      }
      try? await Task.sleep(for: .seconds(6))
      let calls = markdownChat(part: 0)
      draw(dir, "159A", Frame(session: calls), calls)
      let reply = markdownChat(part: 1)
      draw(dir, "159B", Frame(session: reply), reply)
      // 147D: `/re` typed, the menu over the composer.
      let d = ChatSession.preview()["cookie"]!
      d.commands = commands
      d.draft.text = "/re"
      draw(dir, "147D", Frame(session: d), d)
      // 147G: the permission card with the change.
      let g = ChatSession.preview()["cookie"]!
      g.items = Array(g.items.prefix(7))
      g.busy = true
      g.permissionFiles = ["p1": [GuiChatMap.diff(refreshDiff)]]
      let options = [
        PermissionOption(id: "allow", label: "Yes", kind: .allowOnce),
        PermissionOption(id: "always", label: "Yes, and don't ask again", kind: .allowAlways),
        PermissionOption(id: "reject", label: "No", kind: .rejectOnce),
      ]
      draw(
        dir, "147G",
        Frame(
          session: g, prompt: .permission(id: "p1", tool: "Edit", detail: "server/auth/refresh.ts", options: options)),
        g)
      // 147K: a new session, the welcome line with its project pop-up.
      let backend = FakeBackend()
      let k = switchable(backend)
      draw(dir, "147K", Frame(session: k), k)
      _ = backend
      // 147L: the workflow waiting for 运行; 147M: running.
      let l = ChatSession.preview()["cookie"]!
      l.items =
        Array(l.items.prefix(4)) + [
          .tool(ToolItemState(id: "wf1", name: "Workflow", arg: "review-auth-migration", state: .running))
        ]
      l.busy = true
      l.workflowAsk = WorkflowAskState(id: "p-wf", toolId: "wf1", name: "review-auth-migration", phases: phases)
      draw(dir, "147L", Frame(session: l), l)
      let m = ChatSession.preview()["cookie"]!
      m.items = l.items
      m.busy = true
      m.workflows = ["wf1": reviewRun(now: ChatSession.now())]
      draw(dir, "147M", Frame(session: m), m)
      // PRD F23 v1.362: the model picker (tiles; the agents before the first message; search past six families) and the
      // reasoning effort slider, as their popovers draw them.
      let tiles = blankChat()
      tiles.models = models
      tiles.picks.model = "claude-opus-5-5"
      drawPanel(dir, "picker-models", ModelPanel(session: tiles), tiles)
      let agentsBackend = FakeBackend()  // held here: the session's backend is weak
      let agents = switchable(agentsBackend)
      drawPanel(dir, "picker-agents", ModelPanel(session: agents), agents)
      _ = agentsBackend
      let many = blankChat()
      many.models = [
        "Auto", "Composer 2.5", "Composer 2", "GPT-5.5", "GPT-5.4", "GPT-5.5-Codex", "Opus 5.5", "Sonnet 5.5",
        "Gemini Pro 3.1", "Grok 5",
      ].map { PickOption(value: $0.lowercased(), label: $0) }
      many.picks.model = "composer 2.5"
      drawPanel(dir, "picker-search", ModelPanel(session: many), many)
      drawPanel(
        dir, "picker-effort", EffortPanel(levels: ["low", "medium", "high", "xhigh", "max"], picked: "high") { _ in },
        tiles)
      // PRD v1.346: the task list at the foot while a task is left; back in its place once all are done.
      let t = blankChat()
      t.items = taskItems(done: false)
      t.busy = true
      t.run = RunRowState(since: ChatSession.now() - 3400)
      draw(dir, "tasks-foot", Frame(session: t), t)
      let td = blankChat()
      td.items = taskItems(done: true)
      td.busy = true
      draw(dir, "tasks-done", Frame(session: td), td)
    }

    /// The session's pictures as Feed.tsx draws them and the preview steps through them (model.ts `galleryOf`,
    /// ChatMarkdown.tsx `img`), the composer's own group, and the preview's view math (ImagePreview.tsx).
    private static func pictures(_ check: (String, Bool, String) -> Void) {
      func kinds(_ text: AgentText) -> [String] {
        text.blocks.map { block in
          switch block {
          case .paragraph(let words): "p \(String(words.characters))"
          case .pictures(let pictures): "pictures \(pictures.map(\.src))"
          default: "other"
          }
        }
      }
      let code = AgentText("写 `![a](/tmp/a.png)` 就能嵌图")
      let listed = AgentText("- ![shot](/tmp/l.png)\n- 第二项 ![b](/tmp/m.png)")
      let listKinds = listed.blocks.map { block -> String in
        switch block {
        case .list(let items): "list \(items.map { String($0.text.characters) })"
        case .pictures(let pictures): "pictures \(pictures.map(\.src))"
        default: "other"
        }
      }
      check(
        "a picture in a code span stays code; a list's pictures come after it, an item of only a picture goes",
        code.blocks.count == 1 && RenderedBlock.picturePaths(code.blocks, cwd: nil).isEmpty
          && listKinds == ["list [\"第二项 \"]", "pictures [\"/tmp/l.png\", \"/tmp/m.png\"]"],
        "\(code.blocks.count) \(listKinds)")
      let alone = AgentText("![shot](/tmp/a.png)")
      let mixed = AgentText("看 ![a](./shots/b.jpg) 和 ![远程](https://example.com/c.png)")
      check(
        "a paragraph's local pictures become a picture block after its text; a web picture stays in the text",
        kinds(alone) == ["pictures [\"/tmp/a.png\"]"]
          && kinds(mixed) == ["p 看  和 远程", "pictures [\"./shots/b.jpg\"]"],
        "\(kinds(alone)) \(kinds(mixed))")

      var state = GuiState()
      state.apply([
        .items([
          GuiItemChange(index: 0, item: .text(ChatText(id: "t", at: 2, text: "画好了", images: ["/tmp/acp.png"])))
        ])
      ])
      let mapped = blankChat()
      GuiChatMap().apply(state, context: nil, failure: nil, catalog: nil, to: mapped)
      var carried: [String] = []
      if case .text(_, let text, _)? = mapped.items.first { carried = text.images }
      check(
        "the pictures sent with an agent's words reach the transcript", carried == ["/tmp/acp.png"], "\(carried)")

      let chat = blankChat()
      chat.cwd = "/Users/m/proj"
      var shot = ToolItemState(id: "s", name: "Screenshot")
      shot.images = ["/tmp/tool.png"]
      chat.items = [
        .user(UserItemState(id: "u", text: "看图", files: ["/tmp/mine.png", "/tmp/notes.txt"])),
        .tool(shot),
        .text(id: "w", text: AgentText("![a](./out/md.png) ![x](/tmp/doc.pdf)", images: ["/tmp/acp.png"])),
      ]
      let gallery = chat.gallery
      check(
        "the preview steps through yours, the tools', the Markdown's (read in the session's folder), then the words' own",
        gallery == ["/tmp/mine.png", "/tmp/tool.png", "/Users/m/proj/out/md.png", "/tmp/acp.png"], "\(gallery)")
      chat.cwd = nil
      check(
        "a relative Markdown picture with no folder is no picture", !chat.gallery.contains { $0.contains("md.png") },
        "\(chat.gallery)")

      chat.draft.attachments = [
        AttachmentState(path: "/tmp/d1.png"), AttachmentState(path: "/tmp/d.txt"),
        AttachmentState(path: "/tmp/d2.webp"),
      ]
      let opened = ImagePreviewState.at("/tmp/d2.webp", in: chat.draftGallery)
      let lone = ImagePreviewState.at("/tmp/gone.png", in: chat.draftGallery)
      check(
        "the composer's pictures are a preview group of their own",
        opened.paths == ["/tmp/d1.png", "/tmp/d2.webp"] && opened.index == 1 && lone.paths == ["/tmp/gone.png"],
        "\(opened.paths) at \(opened.index)")

      let image = ImageZoom.Size(w: 3000, h: 2000)
      let stage = ImageZoom.Size(w: 1160, h: 760)
      let fit = ImageZoom.fitScale(image, stage)
      let zoomed = ImagePreviewView.wheel(
        dx: 0, dy: -100, zooms: true, at: GuiPoint(x: 200, y: 100), scale: fit, offset: .zero, image: image,
        stage: stage)
      let panned = ImagePreviewView.wheel(
        dx: 30, dy: 40, zooms: false, at: GuiPoint(x: 0, y: 0), scale: 1, offset: .zero, image: image, stage: stage)
      let fitting = ImagePreviewView.wheel(
        dx: 30, dy: 40, zooms: false, at: GuiPoint(x: 0, y: 0), scale: fit, offset: .zero, image: image, stage: stage)
      let expected = ImageZoom.clampScale(fit * exp(1.0))
      check(
        "⌘ + wheel zooms around the pointer; the wheel moves a larger picture and leaves a fitted one",
        zoomed.map { abs($0.scale - expected) < 1e-9 && $0.offset.width < 0 && $0.offset.height < 0 } == true
          && panned.map { $0.offset == CGSize(width: -30, height: -40) } == true && fitting == nil,
        "zoomed \(String(describing: zoomed)), panned \(String(describing: panned))")
      let wide = Thumbnail.naturalSize(CGSize(width: 1920, height: 1200), height: 120)
      let tall = Thumbnail.naturalSize(CGSize(width: 300, height: 600), height: 120)
      let banner = Thumbnail.naturalSize(CGSize(width: 4000, height: 200), height: 120)
      check(
        "a chat picture is 120 high and as wide as its shape, at most 560",
        wide == CGSize(width: 192, height: 120) && tall == CGSize(width: 60, height: 120)
          && banner == CGSize(width: 560, height: 120),
        "\(wide) \(tall) \(banner)")
      check(
        "适应窗口 is greyed only while fitted",
        ImagePreviewView.isFitted(scale: nil, fit: fit, offset: .zero)
          && ImagePreviewView.isFitted(scale: fit, fit: fit, offset: .zero)
          && !ImagePreviewView.isFitted(scale: 1, fit: fit, offset: .zero)
          && !ImagePreviewView.isFitted(scale: fit, fit: fit, offset: CGSize(width: 4, height: 0)),
        "")
    }

    private static func writePicture(_ path: String) {
      let image = NSImage(size: NSSize(width: 300, height: 660), flipped: false) { rect in
        NSColor.white.setFill()
        rect.fill()
        NSColor.systemBlue.setFill()
        NSRect(x: 38, y: 270, width: 224, height: 24).fill()
        ("Sign in to Acme" as NSString).draw(
          at: NSPoint(x: 86, y: 380), withAttributes: [.font: NSFont.systemFont(ofSize: 17)])
        return true
      }
      guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return }
      try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// A popover's content on the window's background, at its own size.
    private static func drawPanel(_ dir: String, _ name: String, _ panel: some View, _ session: ChatSession) {
      let chats = ChatStore(sessions: ["shot": session])
      for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let host = NSHostingView(
          rootView: panel.background(Color(nsColor: .windowBackgroundColor)).environment(chats)
            .environment(PromptStore()).environment(\.locale, AppLang.locale))
        let size = host.fittingSize
        let window = NSWindow(
          contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size), styleMask: [.borderless],
          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(
          to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent("\(name)-\(suffix).png")))
        window.close()
      }
    }

    private static func draw(_ dir: String, _ name: String, _ frame: Frame, _ session: ChatSession) {
      let chats = ChatStore(sessions: ["shot": session])
      for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let size = NSSize(width: 1160, height: 900)
        let view = frame.environment(chats).environment(PromptStore())
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
          contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size), styleMask: [.borderless],
          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(
          to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent("\(name)-\(suffix).png")))
        window.close()
      }
    }
  }
#endif
