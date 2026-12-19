// Replays Vectors/remote-window.json (src/renderer/remote/remote-window.vectors.test.ts): what the window tells the
// phone server about its sessions, the vendors' plan windows, 新建会话's 模型 row and the git button's exits as the
// phone shows them (PRD F22).
import Foundation
import Testing

@testable import WaviKit

private func jsonValue(_ raw: OrderedJSON?) -> JSONValue {
  (try? JSONDecoder().decode(JSONValue.self, from: Data((raw ?? .null).stringify().utf8))) ?? .null
}

private func context(_ raw: OrderedJSON?) -> ContextUsage? {
  guard let o = raw?.object, let percent = o["percent"]?.number else { return nil }
  return ContextUsage(
    percent: percent, usedTokens: o["usedTokens"]?.number, windowTokens: o["windowTokens"]?.number,
    compactAt: o["compactAt"]?.number, compactPercent: o["compactPercent"]?.number)
}

private func sideItems(_ raw: OrderedJSON?) -> [SideItem] {
  (raw?.array ?? []).compactMap { item in
    guard let o = item.object, let id = o["id"]?.string else { return nil }
    return SideItem(
      id: id, title: o["title"]?.string ?? "", model: o["model"]?.string,
      kind: o["kind"]?.string.flatMap(SideItem.Kind.init(rawValue:)),
      glyph: o["glyph"]?.string.flatMap(SessionStatus.init(rawValue:)), detail: o["detail"]?.string,
      attention: o["attention"]?.bool, right: o["right"]?.string)
  }
}

@Test(arguments: OrderedCase.list("remote-window", "hides"))
private func hidePaths(_ c: OrderedCase) {
  let folders = (c["folders"]?.array ?? []).compactMap(\.string)
  #expect(RemoteWindow.hidePaths(c["text"]?.string ?? "", folders) == c["out"]?.string)
}

@Test(arguments: OrderedCase.list("remote-window", "contexts"))
private func contexts(_ c: OrderedCase) throws {
  let usage = try #require(context(c["context"]))
  #expect(RemoteWindow.context(usage).json.stringify() == OrderedJSON.text(c["out"]))
}

@Test(arguments: OrderedCase.list("remote-window", "ships"))
private func ships(_ c: OrderedCase) throws {
  let r = try #require(c["run"]?.object)
  let run = RemoteRunningExit(
    kind: try #require(r["kind"]?.string.flatMap(RemoteExitKind.init(rawValue:))), label: r["label"]?.string ?? "",
    agent: r["agent"]?.string ?? "")
  let folders = (c["folders"]?.array ?? []).compactMap(\.string)
  #expect(RemoteWindow.ship(run, folders: folders).json.stringify() == OrderedJSON.text(c["out"]))
}

@Test(arguments: OrderedCase.list("remote-window", "usages"))
private func usages(_ c: OrderedCase) {
  var usage: [CliAgent: VendorUsage] = [:]
  for (key, v) in c["usage"]?.object?.entries ?? [] {
    guard let vendor = CliAgent(rawValue: key), let o = v.object else { continue }
    let windows = (o["windows"]?.array ?? []).compactMap { w -> UsageWindow? in
      guard let w = w.object, let minutes = w["minutes"]?.number, let percent = w["percent"]?.number else { return nil }
      return UsageWindow(
        minutes: minutes, scope: w["scope"]?.string, percent: percent, resetsAt: w["resetsAt"]?.number,
        rate: w["rate"]?.number)
    }
    usage[vendor] = VendorUsage(vendor: vendor, windows: windows, at: o["at"]?.number ?? 0)
  }
  var accounts: [CliAgent: UsageAccount] = [:]
  for (key, v) in c["accounts"]?.object?.entries ?? [] {
    guard let vendor = CliAgent(rawValue: key), let o = v.object,
      let state = o["state"]?.string.flatMap(UsageAccountState.init(rawValue:))
    else { continue }
    accounts[vendor] = UsageAccount(vendor: vendor, state: state, plan: o["plan"]?.string, at: o["at"]?.number ?? 0)
  }
  let out = RemoteWindow.usage(usage, accounts: accounts, now: c["now"]?.number ?? 0)
  #expect(OrderedJSON.array(out.map(\.json)).stringify() == OrderedJSON.text(c["out"]))
}

@Test(arguments: OrderedCase.list("remote-window", "vendors"))
private func vendors(_ c: OrderedCase) throws {
  let kind = try #require(c["kind"]?.string.flatMap(AgentKind.init(rawValue:)))
  let metrics = c["metrics"]?.object
  let out = RemoteWindow.usageVendor(
    kind, running: metrics?["agent"]?.string.flatMap(CliAgent.init(rawValue:)),
    offPlan: metrics?["plan"] == .bool(false))
  #expect(out?.rawValue == c["out"]?.string)
}

@Test(arguments: OrderedCase.list("remote-window", "models"))
private func models(_ c: OrderedCase) {
  let p = c["picks"]?.object
  let picks = p.map { p in
    var picks = GuiPicks()
    picks.model = p["model"]?.string
    picks.models = p["models"]?.array?.map {
      GuiPicks.Model(value: $0.object?["value"]?.string ?? "", label: $0.object?["label"]?.string ?? "")
    }
    return picks
  }
  let catalog = c["catalog"]?.object.map { o in
    GuiModelCatalog(
      models: (o["models"]?.array ?? []).map {
        GuiConfigValue(value: $0.object?["value"]?.string ?? "", label: $0.object?["label"]?.string ?? "")
      }, current: o["current"]?.string)
  }
  let out = RemoteWindow.agentModels(gui: c["gui"] == .bool(true), picks: picks, catalog: catalog)
  #expect(out.json.stringify() == OrderedJSON.text(c["out"]))
}

@Test(arguments: OrderedCase.list("remote-window", "lists"))
private func lists(_ c: OrderedCase) throws {
  let input = try #require(c["input"]?.object)
  let projects = (input["projects"]?.array ?? []).compactMap { p -> RemoteWindowProject? in
    guard let o = p.object else { return nil }
    return RemoteWindowProject(
      id: o["id"]?.string ?? "", name: o["name"]?.string ?? "", rootPath: o["rootPath"]?.string ?? "")
  }
  let worktrees = (input["worktrees"]?.array ?? []).compactMap { w -> RemoteWindowWorktree? in
    guard let o = w.object else { return nil }
    return RemoteWindowWorktree(
      id: o["id"]?.string ?? "", projectId: o["projectId"]?.string ?? "", branch: o["branch"]?.string ?? "",
      path: o["path"]?.string ?? "", archived: o["archived"] == .bool(true), baseBranch: o["baseBranch"]?.string,
      added: o["added"]?.number.map { Int($0) }, removed: o["removed"]?.number.map { Int($0) })
  }
  let checks = c["checks"]?.object
  let vendors = c["vendors"]?.object
  let sessions = (input["sessions"]?.array ?? []).compactMap { s -> RemoteWindowSession? in
    guard let o = s.object, let id = o["id"]?.string, let kind = o["kind"]?.string.flatMap(AgentKind.init(rawValue:)),
      let status = o["status"]?.string.flatMap(SessionStatus.init(rawValue:))
    else { return nil }
    return RemoteWindowSession(
      id: id, worktreeId: o["worktreeId"]?.string ?? "", kind: kind, title: o["title"]?.string ?? "", status: status,
      starting: o["starting"] == .bool(true), lastActivityAt: o["lastActivityAt"]?.number ?? 0,
      currentAction: o["currentAction"]?.string, statusSince: o["statusSince"]?.number,
      lastReply: o["lastReply"]?.string, agentSessionId: o["agentSessionId"]?.string,
      github: o["github"].flatMap { GitHubLink.parse($0) }, dispatchedBy: o["dispatchedBy"]?.string,
      askingAgents: (o["askingAgents"]?.array ?? []).compactMap(\.string),
      settings: o["settings"].flatMap { SessionSettings.parse($0) }, checks: Remote.windowChecks(checks?[id]),
      context: context(o["context"]), usageVendor: vendors?[id]?.string.flatMap(CliAgent.init(rawValue:)))
  }
  var ships: [String: RemoteRunningExit] = [:]
  for (path, raw) in input["ships"]?.object?.entries ?? [] {
    guard let o = raw.object, let kind = o["kind"]?.string.flatMap(RemoteExitKind.init(rawValue:)) else { continue }
    ships[path] = RemoteRunningExit(kind: kind, label: o["label"]?.string ?? "", agent: o["agent"]?.string ?? "")
  }
  var endings: [String: String] = [:]
  for (path, raw) in input["endings"]?.object?.entries ?? [] { endings[path] = raw.string }
  var items: [String: [SideItem]] = [:]
  for (id, raw) in input["items"]?.object?.entries ?? [] { items[id] = sideItems(raw) }
  let out = RemoteWindow.sessions(
    projects: projects, worktrees: worktrees, sessions: sessions, ships: ships, endings: endings, items: items)
  // Compared as the phone server reads it (`parseWindowSessions`): the TS writes the row's optional fields in its own
  // order, the Swift value in the wire's.
  #expect(out.json.stringify() == OrderedJSON.text(Remote.parseWindowSessions(c["out"])?.json))
}

@Test(arguments: OrderedCase.list("remote-window", "exits"))
private func exits(_ c: OrderedCase) throws {
  let s = jsonValue(c["state"])
  let state = GitButtonState(
    primary: GitPrimary(json: s["primary"]!), idle: s["idle"]!.bool!,
    menu: s["menu"]!.array!.map { $0.array!.map(GitStep.init(json:)) },
    baseSteps: s["baseSteps"]!.array!.map(GitStep.init(json:)), checking: s["checking"]!.bool!,
    base: s["base"]!.string!, openPr: s["openPr"]?.int, done: s["done"]!.bool!)
  let lang: Lang = c["lang"]?.string == "en" ? .en : .zh
  let (primary, secondary) = RemoteWindow.exits(
    state, folders: ["/wt/feat", "/code/acme"], prUrl: c["prUrl"]?.string, lang: lang)
  #expect(
    OrderedJSON.array([primary?.json ?? .null, secondary?.json ?? .null]).stringify() == OrderedJSON.text(c["out"]))
}

@Test func runningExitsAreTheBridgesFour() {
  #expect(RemoteWindow.runningExit(.merge, prOpen: false, agent: "Claude", lang: .zh)?.kind == .main)
  #expect(RemoteWindow.runningExit(.pr, prOpen: false, agent: "Claude", lang: .en)?.label == "Create PR")
  #expect(RemoteWindow.runningExit(.push, prOpen: false, agent: "Claude", lang: .zh) == nil)
  #expect(RemoteWindow.runningExit(.push, prOpen: true, agent: "Claude", lang: .zh)?.kind == .pushPr)
  #expect(RemoteWindow.runningExit(.pushBase, prOpen: false, agent: "", lang: .en)?.label == "Push")
  #expect(RemoteWindow.runningExit(.commit, prOpen: true, agent: "", lang: .zh) == nil)
}

/// 新建会话's 思考程度 and 模式 (Figma B5): the agent's launch efforts and its UI's levels, from its last picks.
@Test func newSessionStartsFromTheAgentsLastPicks() {
  var picks = GuiPicks()
  picks.effort = "high"
  picks.permission = .auto
  var models = RemoteAgentModels(gui: true, models: [])
  models.startPicks(.claude, ui: .gui, picks: picks, lang: .zh)
  #expect(models.efforts?.map(\.value) == LeaderPicks.efforts(.claude))
  #expect(models.efforts?.first { $0.value == "high" }?.label == "高")
  #expect(models.effort == "high" && models.permission == .auto)
  #expect(models.permissions?.map(\.value) == ["ask", "accept-edits", "auto", "full-access"])
  // A pick the agent no longer offers is left out: the agent's own default.
  picks.effort = "turbo"
  picks.permission = .auto
  models.startPicks(.pi, ui: .gui, picks: picks, lang: .zh)
  #expect(models.effort == nil && models.permission == nil)
  #expect(models.permissions?.map(\.value) == ["ask", "accept-edits", "full-access"])
}

/// / 命令 (Figma C4): commands, then skills, as the composer's / menu groups them.
@Test func commandsListCommandsBeforeSkills() {
  let json = RemoteWindow.commands([
    GuiCommand(name: "pdf", description: "Read PDFs", kind: .skill),
    GuiCommand(name: "review", description: "Review a PR", argumentHint: "<pr>"),
    GuiCommand(name: "clear", description: "Clear", argumentHint: ""),
  ])
  #expect(
    json.stringify()
      == #"{"items":[{"name":"review","description":"Review a PR","hint":"<pr>","skill":false},"#
      + #"{"name":"clear","description":"Clear","skill":false},{"name":"pdf","description":"Read PDFs","skill":true}]}"#
  )
}
