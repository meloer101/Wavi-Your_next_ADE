// PRD v1.380 (F21): every agent gets Wavi's dispatch instructions and can lead a project. The per-agent table is
// checked here against the spec's channels and launch arguments.
import Testing

@testable import WaviKit

private let sample = "Line one \"quoted\" \\ back\nline two"
private let dir = "/private/tmp/wavi-501-abc/s \"1\""

private let expectedChannels: [CliAgent: InstructionChannel] = [
  .claude: .args, .codex: .args, .pi: .args, .grok: .args, .qwen: .args, .codebuddy: .args, .auggie: .args,
  .copilot: .env, .opencode: .env, .goose: .env,
  .kimi: .file,
  .cursor: .firstMessage, .gemini: .firstMessage, .amp: .firstMessage, .kiro: .firstMessage,
  .crush: .firstMessage, .antigravity: .firstMessage, .dsh: .firstMessage, .cline: .firstMessage,
  .droid: .firstMessage,
]

private let hardLimited: Set<CliAgent> = [
  .claude, .codex, .pi, .grok, .qwen, .codebuddy, .kimi, .copilot, .auggie, .opencode, .kiro,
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
      #expect(launch.channel == expectedChannels[agent], "\(agent)")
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
      case .opencode:
        #expect(launch.args.isEmpty, "\(agent)")
        #expect(launch.files == ["opencode-instructions.md": sample], "\(agent)")
        let config = try #require(OrderedJSON.parse(launch.env["OPENCODE_CONFIG_CONTENT"] ?? ""))
        #expect(config["instructions"] == .array([.string(dir + "/opencode-instructions.md")]), "\(agent)")
        #expect(config["permissions"] == nil, "\(agent)")
      case .kimi:
        #expect(launch.args == ["--agent-file", dir + "/kimi-agent.md"], "\(agent)")
        #expect(launch.env.isEmpty, "\(agent)")
        let file = try #require(launch.files["kimi-agent.md"])
        #expect(file.contains(sample), "\(agent)")
        #expect(!file.contains("disallowedTools"), "\(agent)")
      case .cursor, .gemini, .amp, .kiro, .crush, .antigravity, .dsh, .cline, .droid:
        #expect(launch.args.isEmpty && launch.env.isEmpty && launch.files.isEmpty, "\(agent)")
      }
    }
  }

  @Test func leaderLaunchPerAgent() throws {
    for agent in CliAgent.allCases {
      let hard = Dispatch.leaderLaunch(.agent(agent), waviDir: dir)
      let args = Dispatch.leaderLaunchArgs(.agent(agent), waviDir: dir)
      #expect(args == hard.args, "\(agent)")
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
        #expect(args == ["--disallowedTools", "Edit", "Write", "NotebookEdit", "MultiEdit"])
      case .copilot:
        #expect(args == ["--deny-tool=write"])
      case .auggie:
        #expect(args == ["--remove-tool", "edit", "--remove-tool", "write"])
      case .kimi:
        #expect(args == ["--agent-file", dir + "/kimi-agent.md"])
      case .kiro:
        #expect(args == ["--agent", "wavi-leader"])
        #expect(hard.env == ["KIRO_AGENT_CONFIG_DIR": dir + "/kiro-agents"])
        let file = try #require(hard.files["kiro-agents/wavi-leader.json"])
        let config = try #require(OrderedJSON.parse(file))
        #expect(config["name"] == .string("wavi-leader"))
        #expect(config["excludedTools"] == .array([.string("write")]))
        #expect(file.contains("fs_write"), "kiro leader agent denies fs_write")
      case .opencode:
        #expect(args.isEmpty, "opencode's leader limit is in its env config")
      default:
        #expect(args.isEmpty && hard.env.isEmpty && hard.files.isEmpty, "\(agent)")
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
        let hard = Dispatch.leaderLaunch(.agent(agent), waviDir: dir)
        #expect(hard.args.isEmpty && hard.env.isEmpty && hard.files.isEmpty, "\(agent)")
        #expect(!Dispatch.leaderPromptFor(agent).contains("your file-editing tools are off"), "\(agent)")
      }
    }
    // kimi: the single --agent-file carries both the prompt and the editing tools it forbids.
    let kimi = Dispatch.instructionLaunch(.kimi, text: sample, leader: true, waviDir: dir)
    #expect(kimi.args == ["--agent-file", dir + "/kimi-agent.md"])
    let kimiFile = try #require(kimi.files["kimi-agent.md"])
    #expect(kimiFile.contains("disallowedTools:\n  - Write\n  - Edit"))
    #expect(kimiFile.contains(sample))
    // opencode: the env config both adds the instruction file and denies edit.
    let opencode = Dispatch.instructionLaunch(.opencode, text: sample, leader: true, waviDir: dir)
    let config = try #require(OrderedJSON.parse(opencode.env["OPENCODE_CONFIG_CONTENT"] ?? ""))
    #expect(config["instructions"] == .array([.string(dir + "/opencode-instructions.md")]))
    #expect(
      config["permissions"]
        == .array([
          .fields([
            ("action", .string("edit")), ("resource", .string("*")), ("effect", .string("deny")),
          ])
        ]))
    // pi: instruction channel and hard limit args both on the launch.
    let pi = Dispatch.instructionLaunch(.pi, text: sample, leader: true, waviDir: dir)
    #expect(pi.args == ["--append-system-prompt", sample, "--exclude-tools", "edit,write"])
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

  @Test func canLeadEveryTerminalAgentNotGui() {
    for agent in CliAgent.allCases {
      #expect(Dispatch.canLead(.agent(agent), ui: .cli), "\(agent)")
      #expect(Dispatch.canLeadCard(.agent(agent), ui: .cli), "\(agent)")
      #expect(!Dispatch.canLead(.agent(agent), ui: .gui), "\(agent)")
      #expect(!Dispatch.canLeadCard(.agent(agent), ui: .gui), "\(agent)")
      #expect(
        Dispatch.leaderBlock(.agent(agent), ui: .gui, check: nil, lang: .en) == "GUI sessions can't be the leader yet",
        "\(agent)")
      #expect(
        Dispatch.leaderBlock(.agent(agent), ui: .cli, check: LeaderCheck(codexSandboxMode: false), lang: .en) == nil)
    }
    #expect(!Dispatch.canLead(.shell) && !Dispatch.canLeadCard(.shell))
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
