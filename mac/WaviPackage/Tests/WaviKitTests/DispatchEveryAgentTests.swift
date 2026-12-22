// PRD v1.380 (F21): every agent gets Wavi's dispatch instructions and can lead a project. The per-agent table is
// checked here against the spec's channels and launch arguments.
import Testing

@testable import WaviKit

private let sample = "Line one \"quoted\" \\ back\nline two"
private let dir = "/private/tmp/wavi-501-abc/s \"1\""

private let expectedChannels: [CliAgent: InstructionChannel] = [
  .claude: .args, .codex: .args, .pi: .args, .grok: .args, .qwen: .args, .codebuddy: .args, .auggie: .args,
  .copilot: .env, .goose: .env,
  .kimi: .file,
  .opencode: .firstMessage, .cursor: .firstMessage, .gemini: .firstMessage, .amp: .firstMessage, .kiro: .firstMessage,
  .crush: .firstMessage, .antigravity: .firstMessage, .dsh: .firstMessage, .cline: .firstMessage,
  .droid: .firstMessage,
]

private let hardLimited: Set<CliAgent> = [
  .claude, .codex, .pi, .grok, .qwen, .codebuddy, .kimi, .copilot, .auggie,
]

@Suite struct DispatchEveryAgentTests {
  @Test func channelsCoverEveryAgent() {
    #expect(CliAgent.allCases.count == expectedChannels.count)
    for agent in CliAgent.allCases {
      #expect(Dispatch.instructionChannel(agent) == expectedChannels[agent], "\(agent)")
    }
  }

  @Test func instructionLaunchPerChannel() throws {
    for agent in CliAgent.allCases {
      let launch = Dispatch.instructionLaunch(agent, text: sample, waviDir: dir)
      switch agent {
      case .claude, .pi, .qwen, .codebuddy:
        #expect(launch.args == ["--append-system-prompt", sample], "\(agent)")
        #expect(launch.env.isEmpty && launch.files.isEmpty, "\(agent)")
      case .codex:
        #expect(launch.args == ["-c", "developer_instructions=\(AgentLaunch.tomlString(sample))"], "\(agent)")
        #expect(launch.env.isEmpty && launch.files.isEmpty, "\(agent)")
      case .grok:
        #expect(launch.args == ["--rules", sample], "\(agent)")
        #expect(launch.env.isEmpty && launch.files.isEmpty, "\(agent)")
      case .auggie:
        #expect(launch.args == ["--rule", dir + "/wavi-instructions.md"], "\(agent)")
        #expect(launch.files == ["wavi-instructions.md": sample], "\(agent)")
        #expect(launch.env.isEmpty, "\(agent)")
      case .copilot:
        #expect(launch.args.isEmpty, "\(agent)")
        #expect(launch.files == ["copilot-instructions/AGENTS.md": sample], "\(agent)")
        #expect(launch.env == ["COPILOT_CUSTOM_INSTRUCTIONS_DIRS": dir + "/copilot-instructions"], "\(agent)")
      case .goose:
        #expect(launch.args.isEmpty, "\(agent)")
        #expect(launch.files == ["goose-instructions.md": sample], "\(agent)")
        #expect(launch.env == ["GOOSE_MOIM_MESSAGE_FILE": dir + "/goose-instructions.md"], "\(agent)")
      case .kimi:
        #expect(launch.args == ["--agent-file", dir + "/kimi-agent.md"], "\(agent)")
        #expect(launch.env.isEmpty, "\(agent)")
        let file = try #require(launch.files["kimi-agent.md"])
        #expect(file.hasSuffix("---\n${base_prompt}\n\n" + sample), "\(agent)")
        #expect(!file.contains("disallowedTools"), "\(agent)")
      case .opencode, .cursor, .gemini, .amp, .kiro, .crush, .antigravity, .dsh, .cline, .droid:
        #expect(launch.args.isEmpty && launch.env.isEmpty && launch.files.isEmpty, "\(agent)")
      }
    }
  }

  @Test func leaderLaunchPerAgent() throws {
    for agent in CliAgent.allCases {
      let args = Dispatch.leaderLaunchArgs(.agent(agent), waviDir: dir)
      switch agent {
      case .claude:
        #expect(
          args == ["--permission-mode", "auto", "--disallowedTools", "Edit", "Write", "NotebookEdit", "MultiEdit"])
      case .codex:
        #expect(
          args == [
            "-c", "default_permissions=\"wavi-leader\"",
            "-c",
            "permissions.wavi-leader={extends=\":read-only\", filesystem={\(AgentLaunch.tomlString(dir))=\"write\"}}",
            "-c", "approval_policy=\"on-request\"",
            "-c", "approvals_reviewer=\"auto_review\"",
          ])
      case .pi:
        #expect(args == ["--exclude-tools", "edit,write"])
      case .grok:
        #expect(args == ["--deny", "Edit", "--deny", "Write"])
      case .qwen:
        #expect(args == ["--exclude-tools", "edit,write_file,notebook_edit"])
      case .codebuddy:
        #expect(
          args == ["Edit", "Write", "NotebookEdit", "MultiEdit"].map { "--disallowedTools=\($0)" })
      case .copilot:
        #expect(args == ["--deny-tool=write"])
      case .auggie:
        #expect(args == ["--remove-tool", "edit", "--remove-tool", "write"])
      default:
        #expect(args.isEmpty, "\(agent)")
      }
    }
  }

  @Test func leaderCombinedLaunch() throws {
    for agent in CliAgent.allCases {
      #expect(
        Dispatch.leaderPromptFor(agent)
          == (hardLimited.contains(agent)
            ? Dispatch.leaderPrompt
            : Dispatch.leaderPromptInstructionOnly),
        "\(agent)")
      if !hardLimited.contains(agent) {
        #expect(Dispatch.leaderLaunchArgs(.agent(agent), waviDir: dir).isEmpty, "\(agent)")
        #expect(!Dispatch.leaderPromptFor(agent).contains("your file-editing tools are off"), "\(agent)")
      }
    }
    // kimi: one --agent-file carries the prompt and the limits; a continued conversation takes neither.
    let kimi = Dispatch.instructionLaunch(.kimi, text: sample, leader: true, waviDir: dir)
    #expect(kimi.args == ["--agent-file", dir + "/kimi-agent.md"])
    let kimiFile = try #require(kimi.files["kimi-agent.md"])
    #expect(kimiFile.contains("disallowedTools: [Edit, Write]\nsubagents: [explore, plan]"))
    #expect(kimiFile.contains("${base_prompt}") && kimiFile.contains(sample))
    let resumed = Dispatch.instructionLaunch(.kimi, text: sample, leader: true, waviDir: dir, continues: true)
    #expect(resumed.args.isEmpty && resumed.files.isEmpty)
    // pi: instruction channel and hard limit args both on the launch.
    let pi = Dispatch.instructionLaunch(.pi, text: sample, leader: true, waviDir: dir)
    #expect(pi.args == ["--exclude-tools", "edit,write", "--append-system-prompt", sample])
  }

  @Test func firstMessageHint() {
    for agent in CliAgent.allCases {
      let hinted = Dispatch.withFirstMessageHint("Do the work", agent: agent)
      if expectedChannels[agent] == .firstMessage {
        #expect(hinted == Dispatch.firstMessageHint + "\n\nDo the work", "\(agent)")
      } else {
        #expect(hinted == "Do the work", "\(agent)")
      }
    }
  }

  @Test func leaderLimitsComeBeforeTheInstructions() {
    for agent in [CliAgent.claude, .codebuddy] {
      let args = Dispatch.instructionLaunch(agent, text: sample, leader: true, waviDir: dir).args
      #expect(args.suffix(2) == ["--append-system-prompt", sample], "\(agent)")
    }
  }

  @Test func firstMessageHintInChatsAndSlashCommands() {
    let hinted = Dispatch.firstMessageHint + "\n\nDo the work"
    // ACP chats get no launch flags; a variable still reaches them.
    #expect(Dispatch.withFirstMessageHint("Do the work", agent: .qwen, ui: .gui) == hinted)
    #expect(Dispatch.withFirstMessageHint("Do the work", agent: .kimi, ui: .gui) == hinted)
    #expect(Dispatch.withFirstMessageHint("Do the work", agent: .goose, ui: .gui) == "Do the work")
    #expect(Dispatch.withFirstMessageHint("Do the work", agent: .claude, ui: .gui) == "Do the work")
    #expect(Dispatch.withFirstMessageHint("Do the work", agent: .codex, ui: .gui) == "Do the work")
    #expect(Dispatch.withFirstMessageHint("/code-review main", agent: .gemini) == "/code-review main")
    #expect(Dispatch.withFirstMessageHint("", agent: .gemini) == "")
    #expect(Dispatch.withFirstMessageHint(" \n ", agent: .gemini) == " \n ")
  }

  @Test func onlyAContinuedConversationKeepsItsLeaderPrompt() {
    // Amp has no way back into a conversation: its restored leader is told again.
    #expect(!AgentLaunch.continuesConversation(.amp, resume: AgentLaunch.continueLatest))
    #expect(AgentLaunch.continuesConversation(.cursor, resume: AgentLaunch.continueLatest))
    #expect(!AgentLaunch.continuesConversation(.droid, resume: AgentLaunch.continueLatest))
    #expect(AgentLaunch.continuesConversation(.gemini, resume: "0f3a"))
    #expect(!AgentLaunch.continuesConversation(.gemini, resume: nil))
  }

  /// The whole command line of every agent's leader with a first message, dispatch on and off: the message is the last
  /// word, and the word before it cannot collect it. That is `--`, the prompt flag, a flag carrying its own value
  /// (`--x=y`), the binary or its subcommand, or the value of a flag listed here as taking one value only. A flag the
  /// list does not know fails, however it is spelled.
  @Test func aLeadersFirstMessageIsItsOwnArgument() throws {
    let message = "Fix the form"
    let oneValue: [CliAgent: Set<String>] = [
      .pi: ["--append-system-prompt", "--exclude-tools"], .auggie: ["--rule", "--remove-tool"],
      .codebuddy: ["--append-system-prompt"],
    ]
    for agent in CliAgent.allCases {
      for dispatchOn in [true, false] {
        let extra =
          dispatchOn
          ? Dispatch.instructionLaunch(agent, text: sample, leader: true, waviDir: dir).args
          : Dispatch.leaderLaunchArgs(.agent(agent))
        let argv = try AgentLaunch.argv(
          agent, realCwd: "/code/acme", options: AgentLaunchOptions(initialPrompt: message, extraArgs: extra))
        let label = "\(agent) dispatch \(dispatchOn) \(argv)"
        guard AgentLaunch.promptOnCommandLine(agent) else {
          #expect(!argv.contains(message), "\(label)")
          continue
        }
        #expect(argv.last == message, "\(label)")
        let before = try #require(argv.dropLast().last)
        var ends = ["--", agent.cliBinary] + (agent.spec.baseArgs?.suffix(1) ?? [])
        if case .flag(let flag) = agent.spec.prompt { ends.append(flag) }
        let carriesItsValue = before.hasPrefix("-") && before.contains("=")
        let valueOfOneValueFlag = argv.count > 2 && oneValue[agent]?.contains(argv[argv.count - 3]) == true
        #expect(ends.contains(before) || carriesItsValue || valueOfOneValueFlag, "\(label)")
      }
    }
  }

  @Test func canLeadEveryTerminalAgentNotGui() {
    for agent in CliAgent.allCases {
      #expect(Dispatch.canLead(.agent(agent), ui: .cli), "\(agent)")
      #expect(!Dispatch.canLead(.agent(agent), ui: .gui), "\(agent)")
      #expect(
        Dispatch.leaderBlock(.agent(agent), ui: .gui, check: nil, lang: .en) == "GUI sessions can't be the leader yet",
        "\(agent)")
      #expect(
        Dispatch.leaderBlock(.agent(agent), ui: .cli, check: LeaderCheck(codexSandboxMode: false), lang: .en) == nil)
    }
    #expect(!Dispatch.canLead(.shell))
    #expect(Dispatch.leaderBlock(.shell, ui: .cli, check: nil, lang: .zh) == "终端不能当 leader")
    #expect(
      Dispatch.leaderBlock(.agent(.codex), ui: .cli, check: LeaderCheck(codexSandboxMode: true), lang: .en)
        == "config.toml sets sandbox_mode")
    #expect(
      Dispatch.leaderBlock(.agent(.codex), ui: .cli, check: LeaderCheck(codexSandboxMode: true), lang: .zh)
        == "config.toml 设了 sandbox_mode")
  }

  @Test func sanitizeLeadersKeepsThirdAgentDropsGui() throws {
    let json = """
      {"version":2,"projects":[{"id":"p1","name":"acme","rootPath":"/code/acme"},      {"id":"p2","name":"beta","rootPath":"/code/beta"},      {"id":"p3","name":"gamma","rootPath":"/code/gamma"},      {"id":"p4","name":"delta","rootPath":"/code/delta"}],      "worktrees":[{"id":"w1","projectId":"p1","branch":"main","path":"/code/acme","isMain":true},      {"id":"w2","projectId":"p2","branch":"main","path":"/code/beta","isMain":true},      {"id":"w3","projectId":"p3","branch":"main","path":"/code/gamma","isMain":true},      {"id":"w4","projectId":"p4","branch":"main","path":"/code/delta","isMain":true}],      "sessions":[{"id":"s-pi","worktreeId":"w1","kind":"pi","title":"Pi","startedAt":1,"lastActivityAt":2},      {"id":"s-gui","worktreeId":"w2","kind":"gemini","ui":"gui","title":"GUI","startedAt":1,"lastActivityAt":2},      {"id":"s-claude","worktreeId":"w3","kind":"claude","title":"Claude","startedAt":1,"lastActivityAt":2},      {"id":"s-shell","worktreeId":"w4","kind":"shell","title":"Shell","startedAt":1,"lastActivityAt":2}],      "leaderSessions":{"p1":"s-pi","p2":"s-gui","p3":"s-claude","p4":"s-shell"}}
      """
    let file = try #require(WorkspaceFile.sanitize(OrderedJSON.parse(json), now: 1))
    #expect(file.leaderSessions["p1"] == "s-pi")
    #expect(file.leaderSessions["p2"] == nil)
    #expect(file.leaderSessions["p3"] == "s-claude")
    #expect(file.leaderSessions["p4"] == nil)
  }
}
