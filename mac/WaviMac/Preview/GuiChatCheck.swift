// Debug builds only: `-WaviGuiChatCheck <out.json>` (with `-WaviProfile <dir>`) checks the GUI chat of ROADMAP N4 P12
// along its real code paths, with scripted agent states (GuiState folded from GuiEvents) and a fake backend in place
// of the agent, then quits (0 when every check passed):
// - an edited message's versions (‹ 2 / 2 ›), switching to the earlier one (read-only) and back; edit and rewind reach
//   the agent and put the message back in the composer;
// - folding thresholds at the transcript's line height; Markdown blocks and the highlighter's code colours;
// - a subagent's items under its call; the run row (the running call, or 思考中) and its clock.
// `-WaviGuiChatShots <dir>`: the Figma 147 frames this unit draws, off screen, light and dark.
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
          var results = await run()
          if let shots { shoot(shots) }
          results.append(Result(check: "the check ran to its end", pass: true, detail: ""))
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          exit(results.allSatisfy(\.pass) ? 0 : 1)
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

      func send(_ text: String, attachments: [String]) { sent.append(text) }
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
      func answerWorkflow(_ id: String, allow: Bool) { workflowAnswers.append((id, allow)) }
      func stopWorkflow(_ taskId: String) { stoppedTasks.append(taskId) }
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

    private static func run() async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      await transcript(check)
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

      // Folding at the transcript's line height (13 pt on 19 pt lines).
      let line = Double(ChatSize.lineHeight(AppSettings.defaults.appearance.chat.fontSize))
      check(
        "a message folds only when 3 lines or more hide past its 10 (19 pt lines)",
        line == 19 && !GuiFeed.foldsMessage(height: 12 * line, line: line, rows: GuiFeed.foldRows)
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
        case .code(let language, _): "code \(language ?? "")"
        case .list(let items): "list \(items.map(\.marker).joined(separator: ","))"
        case .quote: "quote"
        case .table(let header, let alignments, let rows):
          "table \(header.count)x\(rows.count) \(alignments.map(\.rawValue))"
        case .rule: "rule"
        }
      }
      check(
        "the agent's words are drawn as Markdown blocks",
        kinds == ["h2", "list 1.,2.", "code swift", "table 2x1 [\"leading\", \"trailing\"]"], "\(kinds)")
      let lines = await CodeHighlighter.shared.lines("let x = \"a\"", language: "swift")
      let code = CodeBlockView(language: "swift", code: "let x = \"a\"")
      let roles = (lines ?? []).flatMap { $0 }.compactMap { Highlight.role($0.kind)?.rawValue }
      let coloured =
        lines.map { CodeColors.attributed($0.first ?? []).runs.contains { $0.foregroundColor != nil } } ?? false
      check(
        "a code block is coloured by the highlighter in the terminal's colours",
        roles.contains("keyword") && roles.contains("string") && coloured && !code.attributed.characters.isEmpty,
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

    // MARK: - Pictures

    /// Figma 147's chat column, 1160 × 900 as the frames crop it (the window without its sidebar): the transcript from
    /// the top, the composer floating 16 over the bottom.
    private struct Frame: View {
      let session: ChatSession
      var image: ImagePreviewState?
      var jump = false

      var body: some View {
        ZStack(alignment: .bottom) {
          VStack(spacing: 0) {
            TranscriptView(sessionID: "shot", session: session)
              .frame(width: 680)
              .padding(.top, 76)
            Spacer(minLength: 0)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
          VStack(spacing: 8) {
            if jump { JumpToLatest {} }
            ComposerView(sessionID: "shot", agent: .claude)
          }
          .frame(width: 680)
          .padding(.bottom, 16)
          if image != nil { ImagePreviewView(state: .constant(image)) }
        }
        .frame(width: 1160, height: 900)
        .background(Color(nsColor: .windowBackgroundColor))
      }
    }

    private static func shoot(_ dir: String) {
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
      let e = ChatSession.preview()["cookie"]!
      draw(dir, "147E", Frame(session: e, image: ImagePreviewState(paths: [picture, picture], index: 0)), e)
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
