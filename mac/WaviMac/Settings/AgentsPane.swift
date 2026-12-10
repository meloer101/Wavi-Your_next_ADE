// 设置 · 智能体 (Figma 139A; src/renderer/settings/AgentsPane.tsx, PRD F4): the agent CLIs 新建会话 can start. 已安装
// lists each with its version and whether Wavi knows its state exactly (准确: per-launch hooks or the terminal's
// program-status protocol) or only estimates it from the title (估计); 没装 offers the vendor's install command to copy
// — Wavi never installs anything. The first three missing ones show, the rest behind 显示其余 N 家.
import AppKit
import SwiftUI
import WaviCore
import WaviKit

struct AgentsPane: View {
  /// Missing CLIs shown before 显示其余 N 家 (139A draws three).
  static let shownMissing = 3

  @State private var installed: Set<CliAgent>?
  @State private var versions: [CliAgent: String] = [:]
  @State private var allMissing = false
  @State private var copied: CliAgent?

  var body: some View {
    SettingsPane(title: SettingsSection.agents.title) {
      if let installed {
        let found = CliAgent.allCases.filter(installed.contains)
        let missing = CliAgent.allCases.filter { !installed.contains($0) }
        SettingsGroup(title: "已安装") {
          if found.isEmpty {
            Text("一个都没有找到。")
              .font(.system(size: 13))
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
              .padding(.horizontal, 14)
          }
          ForEach(found, id: \.self) { agent in installedRow(agent) }
        }
        if !missing.isEmpty {
          SettingsGroup(title: "没装 · \(missing.count) 家") {
            ForEach(shownMissing(missing), id: \.self) { agent in
              missingRow(agent)
            }
            if missing.count > Self.shownMissing {
              Button {
                allMissing.toggle()
              } label: {
                Text(Self.moreText(allMissing, missing.count))
                  .font(.system(size: 13))
                  .foregroundStyle(.secondary)
                  .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                  .padding(.horizontal, 14)
                  .contentShape(.rect)
              }
              .buttonStyle(.plain)
              .accessibilityAddTraits(allMissing ? .isSelected : [])
            }
          }
        }
      } else {
        Text("正在查找…")
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
      }
    }
    .task {
      let found = await AgentDetection.detect().agents
      installed = found
      versions = await AgentVersionProbe.versions(of: CliAgent.allCases.filter(found.contains))
    }
    #if DEBUG
      .onChange(of: drawn, initial: true) { _, lines in SettingsPanesProbe.agents = lines }
      .onAppear {
        SettingsPanesProbe.toggleMissing = { allMissing.toggle() }
        SettingsPanesProbe.copy = copy
      }
    #endif
  }

  private func shownMissing(_ missing: [CliAgent]) -> [CliAgent] {
    allMissing ? missing : Array(missing.prefix(Self.shownMissing))
  }

  static func moreText(_ unfolded: Bool, _ missing: Int) -> LocalizedStringResource {
    unfolded ? "收起" : "显示其余 \(missing - shownMissing) 家"
  }

  static func accuracyText(_ agent: CliAgent, _ version: String?) -> LocalizedStringResource {
    AgentVersions.accuracy(agent, version) == .precise ? "状态 准确" : "状态 估计"
  }

  static func noteText(_ agent: CliAgent, _ version: String?) -> LocalizedStringResource? {
    AgentVersions.upgradeFor(agent, version).map { "升级到 \($0) 以上才有准确状态" }
  }

  static func copyText(_ copied: Bool) -> LocalizedStringResource { copied ? "已复制" : "复制安装命令" }

  #if DEBUG
    /// The rows as drawn, for SettingsPanesCheck: each installed CLI (name, version, status, note), each missing one
    /// shown with its button, then 显示其余 / 收起.
    private var drawn: [String] {
      guard let installed else { return [] }
      let missing = CliAgent.allCases.filter { !installed.contains($0) }
      let found = CliAgent.allCases.filter(installed.contains).map { agent in
        let version = versions[agent]
        return [
          agent.spec.label, version ?? "", String(localized: Self.accuracyText(agent, version)),
          Self.noteText(agent, version).map { String(localized: $0) } ?? "",
        ].joined(separator: " | ")
      }
      let shown = shownMissing(missing).map {
        "\($0.spec.label) | \(String(localized: Self.copyText(copied == $0)))"
      }
      let more = missing.count > Self.shownMissing ? [String(localized: Self.moreText(allMissing, missing.count))] : []
      return found + shown + more
    }
  #endif

  private func installedRow(_ agent: CliAgent) -> some View {
    let version = versions[agent]
    return HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        AgentName(agent: agent)
        if let note = Self.noteText(agent, version) {
          Text(note)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.leading, 24)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if let version {
        Text(verbatim: version)
          .font(.system(size: 12))
          .monospacedDigit()
          .foregroundStyle(.tertiary)
      }
      Text(Self.accuracyText(agent, version))
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 4)
    .frame(minHeight: 36)
    .accessibilityElement(children: .combine)
  }

  private func missingRow(_ agent: CliAgent) -> some View {
    HStack(spacing: 12) {
      AgentName(agent: agent)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button(String(localized: Self.copyText(copied == agent))) { copy(agent) }
        .controlSize(.small)
        .help(Text(verbatim: agent.spec.install))
    }
    .padding(.horizontal, 14)
    .frame(height: 36)
  }

  private func copy(_ agent: CliAgent) {
    let board = NSPasteboard.general
    board.clearContents()
    if board.setString(agent.spec.install, forType: .string) { copied = agent }
  }
}

/// The CLI's mark, its name after it (139A).
private struct AgentName: View {
  let agent: CliAgent

  var body: some View {
    HStack(spacing: 8) {
      AgentMark(agent: AgentMarkKind(.agent(agent)))
      Text(verbatim: agent.spec.label)
        .font(.system(size: 13))
        .lineLimit(1)
    }
  }
}

/// `--version` of each installed agent CLI, once per app run (agents-installed.ts `agentVersion` / `agentVersions`):
/// run from the login shell's PATH with stdin closed and no TTY, 5 s at most; an answer without a version is asked
/// again next time.
enum AgentVersionProbe {
  @MainActor private static var known: [CliAgent: String] = [:]

  @MainActor
  static func versions(of agents: [CliAgent]) async -> [CliAgent: String] {
    let missing = agents.filter { known[$0] == nil }
    if !missing.isEmpty {
      let env = AppEnvironment.current()
      let path = await LoginPath.once(environment: env) ?? env["PATH"] ?? ""
      let found = await withTaskGroup(of: (CliAgent, String?).self) { group in
        for agent in missing {
          group.addTask { (agent, await version(agent, path: path, env: env)) }
        }
        var found: [CliAgent: String] = [:]
        for await (agent, version) in group { if let version { found[agent] = version } }
        return found
      }
      known.merge(found) { old, _ in old }
    }
    return known.filter { agents.contains($0.key) }
  }

  private static func version(_ agent: CliAgent, path: String, env: [String: String]) async -> String? {
    guard let binary = AgentsInstalled.agentBinaryPath(agent, path, home: AgentsInstalled.home(env)) else {
      return nil
    }
    var runEnv = env
    runEnv["NO_COLOR"] = "1"
    runEnv["CI"] = "1"
    let ran = await ProcessRunner.run(
      binary, ["--version"],
      RunOptions(cwd: AgentsInstalled.home(env), env: runEnv, timeoutMs: 5000, lang: .en))
    return AgentVersions.fromOutput(String((ran.stdout + ran.stderr).prefix(4096)))
  }
}
