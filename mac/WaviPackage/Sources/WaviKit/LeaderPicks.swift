// A card leader's picks (PRD F9 v1.275, Figma 146F; port of src/renderer/tasks/picks.ts): per agent its models under
// 默认 — none for a CLI without a model flag, the agent's own "default" entry being 默认 — and its effort levels (none
// for a CLI without an effort flag). A remembered model or effort the menu no longer lists reads as 默认.
public enum LeaderPicks {
  /// `modelsFor`: the models the menu lists under 默认.
  public static func models(_ agent: CliAgent, probed: [GuiConfigValue]) -> [GuiConfigValue] {
    guard agent.spec.modelFlag != nil else { return [] }
    return probed.filter { $0.value != "default" && AgentLaunch.isLaunchModel($0.value) }
  }

  /// `effortsOf`: the effort levels the effort menu lists under 默认, those a command line takes.
  public static func efforts(_ agent: CliAgent) -> [String] {
    (agent.spec.effort?.values ?? []).filter(AgentLaunch.isLaunchEffort)
  }

  /// `usedPick`: what is really passed.
  public static func usedPick(_ remembered: String?, offered: [String]) -> String? {
    guard let remembered, offered.contains(remembered) else { return nil }
    return remembered
  }
}
