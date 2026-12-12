// The TS shapes of the hook → event → status types, for replaying the vectors of hook-normalize.json,
// hook-payload.json, session-meta.json, agent-events.json and session-state-machine.json: each Swift value is written
// as the JSON the TS `JSON.stringify` gives (undefined fields left out), and the inputs are read back from it.
import Testing

@testable import WaviKit

/// One vector, named in the test report by `name` instead of its whole JSON.
struct VectorCase: Sendable, CustomTestStringConvertible {
  let name: String
  let value: JSONValue
  var testDescription: String { name }

  static func list(_ file: String, _ section: String, name: (JSONValue, Int) -> String) -> [VectorCase] {
    let items = Vectors.load(file, as: JSONValue.self)[section]?.array ?? []
    return items.enumerated().map { VectorCase(name: name($1, $0), value: $1.expandingRuns) }
  }
}

extension JSONValue {
  /// The vector files store runs of 1000 or more of one UTF-16 unit as `⟦<count>×<unit>⟧`.
  var expandingRuns: JSONValue {
    switch self {
    case .string(let s): .string(Self.expand(s))
    case .array(let a): .array(a.map(\.expandingRuns))
    case .object(let o): .object(o.mapValues(\.expandingRuns))
    default: self
    }
  }

  static func expand(_ s: String) -> String {
    guard s.contains("⟦") else { return s }
    let units = Array(s.utf16)
    var out: [UInt16] = []
    var i = 0
    while i < units.count {
      if units[i] == 0x27E6, let times = units[(i + 1)...].firstIndex(of: 0xD7), times + 2 < units.count,
        units[times + 2] == 0x27E7, let count = Int(String(decoding: units[(i + 1)..<times], as: UTF16.self))
      {
        out.append(contentsOf: repeatElement(units[times + 1], count: count))
        i = times + 3
      } else {
        out.append(units[i])
        i += 1
      }
    }
    return String(decoding: out, as: UTF16.self)
  }

  var int: Int? { number.map { Int($0) } }
}

// MARK: - Swift -> TS JSON

private func str(_ s: String?) -> JSONValue? { s.map(JSONValue.string) }
private func num(_ n: Double?) -> JSONValue? { n.map(JSONValue.number) }
private func num(_ n: Int?) -> JSONValue? { n.map { JSONValue.number(Double($0)) } }
private func flag(_ b: Bool) -> JSONValue? { b ? .bool(true) : nil }

extension ContextUsage {
  var json: JSONValue {
    .fields([
      ("percent", .number(percent)), ("usedTokens", num(usedTokens)), ("windowTokens", num(windowTokens)),
      ("compactAt", num(compactAt)), ("compactPercent", num(compactPercent)),
    ])
  }

  init?(json: JSONValue) {
    guard let o = json.object, let percent = o["percent"]?.number else { return nil }
    self.init(
      percent: percent, usedTokens: o["usedTokens"]?.number, windowTokens: o["windowTokens"]?.number,
      compactAt: o["compactAt"]?.number, compactPercent: o["compactPercent"]?.number)
  }
}

extension VendorUsage {
  var json: JSONValue {
    .fields([
      ("vendor", .string(vendor.rawValue)),
      (
        "windows",
        .array(
          windows.map {
            .fields([
              ("minutes", .number($0.minutes)), ("scope", str($0.scope)), ("percent", .number($0.percent)),
              ("resetsAt", num($0.resetsAt)), ("rate", num($0.rate)),
            ])
          })
      ),
      ("at", .number(at)), ("complete", complete.map(JSONValue.bool)),
    ])
  }
}

extension AutoCompactRule {
  var json: JSONValue {
    .fields([("enabled", .bool(enabled)), ("window", num(window)), ("percentOverride", num(percentOverride))])
  }

  init(json: JSONValue) {
    self.init(
      enabled: json["enabled"] == .bool(true), window: json["window"]?.number,
      percentOverride: json["percentOverride"]?.number)
  }
}

extension MetaReading {
  var json: JSONValue {
    .fields([
      ("context", context.map { $0?.json ?? .null }), ("usage", usage?.json), ("plan", plan.map(JSONValue.bool)),
    ])
  }
}

extension WorkflowRun {
  var json: JSONValue {
    .fields([
      ("key", .string(key)), ("runId", str(runId)), ("toolUseId", str(toolUseId)), ("taskId", str(taskId)),
      ("name", .string(name)), ("status", .string(status.rawValue)),
      ("phases", .array(phases.map { .fields([("title", .string($0.title)), ("detail", str($0.detail))]) })),
      (
        "agents",
        .array(
          agents.map {
            .fields([
              ("id", str($0.id)), ("label", .string($0.label)), ("phase", num($0.phase)),
              ("state", .string($0.state.rawValue)), ("model", str($0.model)), ("startedAt", num($0.startedAt)),
              ("ms", num($0.ms)), ("error", str($0.error)),
            ])
          })
      ),
      ("tokens", num(tokens)), ("startedAt", num(startedAt)), ("ms", num(ms)), ("error", str(error)),
    ])
  }

  init?(json: JSONValue) {
    guard let o = json.object, let key = o["key"]?.string, let name = o["name"]?.string,
      let status = o["status"]?.string.flatMap(WorkflowStatus.init(rawValue:))
    else { return nil }
    let phases = (o["phases"]?.array ?? []).compactMap { p in
      p["title"]?.string.map { WorkflowPhase(title: $0, detail: p["detail"]?.string) }
    }
    let agents = (o["agents"]?.array ?? []).compactMap { a -> WorkflowAgent? in
      guard let label = a["label"]?.string, let phase = a["phase"]?.int,
        let state = a["state"]?.string.flatMap(WorkflowAgentState.init(rawValue:))
      else { return nil }
      return WorkflowAgent(
        id: a["id"]?.string, label: label, phase: phase, state: state, model: a["model"]?.string,
        startedAt: a["startedAt"]?.number, ms: a["ms"]?.number, error: a["error"]?.string)
    }
    self.init(
      key: key, runId: o["runId"]?.string, toolUseId: o["toolUseId"]?.string, taskId: o["taskId"]?.string, name: name,
      status: status, phases: phases, agents: agents, tokens: o["tokens"]?.number, startedAt: o["startedAt"]?.number,
      ms: o["ms"]?.number, error: o["error"]?.string)
  }
}

extension TeamState {
  var json: JSONValue {
    .fields([
      ("startedAt", .number(startedAt)),
      (
        "members",
        .array(
          members.map { m in
            .fields([
              ("name", .string(m.name)), ("agentId", .string(m.agentId)), ("model", str(m.model)),
              ("state", .string(m.state.rawValue)), ("action", str(m.action)),
              (
                "spans",
                .array(
                  m.spans.map {
                    .fields([("from", .number($0.from)), ("to", num($0.to)), ("kind", .string($0.kind.rawValue))])
                  })
              ),
            ])
          })
      ),
      (
        "messages",
        .array(
          messages.map {
            .fields([
              ("from", .string($0.from)), ("to", .string($0.to)), ("text", .string($0.text)), ("at", .number($0.at)),
            ])
          })
      ),
    ])
  }

  init?(json: JSONValue) {
    guard let o = json.object, let startedAt = o["startedAt"]?.number else { return nil }
    let members = (o["members"]?.array ?? []).compactMap { m -> TeamMember? in
      guard let name = m["name"]?.string, let agentId = m["agentId"]?.string,
        let state = m["state"]?.string.flatMap(TeamMemberState.init(rawValue:))
      else { return nil }
      let spans = (m["spans"]?.array ?? []).compactMap { s -> TeamSpan? in
        guard let from = s["from"]?.number, let kind = s["kind"]?.string.flatMap(TeamSpan.Kind.init(rawValue:)) else {
          return nil
        }
        return TeamSpan(from: from, to: s["to"]?.number, kind: kind)
      }
      return TeamMember(
        name: name, agentId: agentId, model: m["model"]?.string, state: state, action: m["action"]?.string, spans: spans
      )
    }
    let messages = (o["messages"]?.array ?? []).compactMap { m -> TeamMessage? in
      guard let from = m["from"]?.string, let to = m["to"]?.string, let text = m["text"]?.string,
        let at = m["at"]?.number
      else { return nil }
      return TeamMessage(from: from, to: to, text: text, at: at)
    }
    self.init(startedAt: startedAt, members: members, messages: messages)
  }
}

extension AgentEvent {
  var json: JSONValue {
    func event(_ type: String, _ fields: [(String, JSONValue?)] = []) -> JSONValue {
      .fields([("type", .string(type))] + fields)
    }
    switch self {
    case .sessionStart(let id): return event("session-start", [("agentSessionId", str(id))])
    case .promptSubmit(let prompt): return event("prompt-submit", [("prompt", .string(prompt))])
    case .toolStart(let tool, let input, let agentId):
      return event("tool-start", [("tool", .string(tool)), ("input", .object(input)), ("agentId", str(agentId))])
    case .toolEnd(let tool, let input, let ok, let agentId):
      return event(
        "tool-end", [("tool", .string(tool)), ("input", .object(input)), ("ok", .bool(ok)), ("agentId", str(agentId))])
    case .permissionRequest(let tool, let input, let agentId):
      return event(
        "permission-request", [("tool", .string(tool)), ("input", .object(input)), ("agentId", str(agentId))])
    case .subagentStop(let agentId): return event("subagent-stop", [("agentId", .string(agentId))])
    case .notification(let kind): return event("notification", [("kind", .string(kind.rawValue))])
    case .stop(let message, let workflows):
      return event("stop", [("message", str(message)), ("workflows", num(workflows))])
    case .stopFailure(let message, let reason):
      return event("stop-failure", [("message", str(message)), ("reason", str(reason))])
    case .sessionEnd(let reason): return event("session-end", [("reason", str(reason))])
    case .agentTitle(let title): return event("agent-title", [("title", .string(title))])
    case .context(let context): return event("context", [("context", context?.json ?? .null)])
    case .todos(let items):
      return event(
        "todos",
        [
          (
            "items",
            .array(
              items.map {
                .fields([
                  ("id", .string($0.id)), ("text", .string($0.text)), ("activeText", str($0.activeText)),
                  ("status", .string($0.status.rawValue)),
                ])
              })
          )
        ])
    case .checks(let checks): return event("checks", [("checks", checks.jsonValue)])
    case .agentExit: return event("agent-exit")
    case .billing(let plan): return event("billing", [("plan", .bool(plan))])
    case .subagents(let items):
      return event(
        "subagents",
        [
          (
            "items",
            .array(
              items.map { .fields([("id", .string($0.id)), ("title", .string($0.title)), ("model", str($0.model))]) })
          )
        ])
    case .crons(let items):
      return event(
        "crons",
        [
          (
            "items",
            .array(
              items.map {
                .fields([
                  ("schedule", .string($0.schedule)), ("recurring", .bool($0.recurring)),
                  ("prompt", .string($0.prompt)),
                ])
              })
          )
        ])
    case .workflows(let runs): return event("workflows", [("runs", .array(runs.map(\.json)))])
    case .team(let team): return event("team", [("team", team?.json ?? .null)])
    case .agentSettings(let model, let effort, let permission):
      return event("agent-settings", [("model", str(model)), ("effort", str(effort)), ("permission", str(permission))])
    }
  }

  init?(json: JSONValue) {
    guard let o = json.object, let type = o["type"]?.string else { return nil }
    let input = o["input"]?.object ?? [:]
    let tool = o["tool"]?.string ?? ""
    switch type {
    case "session-start": self = .sessionStart(agentSessionId: o["agentSessionId"]?.string)
    case "prompt-submit": self = .promptSubmit(prompt: o["prompt"]?.string ?? "")
    case "tool-start": self = .toolStart(tool: tool, input: input, agentId: o["agentId"]?.string)
    case "tool-end":
      self = .toolEnd(tool: tool, input: input, ok: o["ok"] == .bool(true), agentId: o["agentId"]?.string)
    case "permission-request": self = .permissionRequest(tool: tool, input: input, agentId: o["agentId"]?.string)
    case "subagent-stop": self = .subagentStop(agentId: o["agentId"]?.string ?? "")
    case "notification":
      guard let kind = o["kind"]?.string.flatMap(NotificationKind.init(rawValue:)) else { return nil }
      self = .notification(kind: kind)
    case "stop": self = .stop(message: o["message"]?.string, workflows: o["workflows"]?.int)
    case "stop-failure": self = .stopFailure(message: o["message"]?.string, reason: o["reason"]?.string)
    case "session-end": self = .sessionEnd(reason: o["reason"]?.string)
    case "agent-title": self = .agentTitle(title: o["title"]?.string ?? "")
    case "context": self = .context(o["context"].flatMap(ContextUsage.init(json:)))
    case "todos":
      self = .todos(
        (o["items"]?.array ?? []).compactMap { i in
          guard let id = i["id"]?.string, let text = i["text"]?.string,
            let status = i["status"]?.string.flatMap(TodoStatus.init(rawValue:))
          else { return nil }
          return TodoItem(id: id, text: text, activeText: i["activeText"]?.string, status: status)
        })
    case "checks":
      guard let checks = TurnChecks(json: o["checks"] ?? .null) else { return nil }
      self = .checks(checks)
    case "agent-exit": self = .agentExit
    case "billing": self = .billing(plan: o["plan"] == .bool(true))
    case "subagents":
      self = .subagents(
        (o["items"]?.array ?? []).compactMap { i in
          guard let id = i["id"]?.string, let title = i["title"]?.string else { return nil }
          return SubagentInfo(id: id, title: title, model: i["model"]?.string)
        })
    case "crons":
      self = .crons(
        (o["items"]?.array ?? []).compactMap { i in
          guard let schedule = i["schedule"]?.string else { return nil }
          return SessionCron(
            schedule: schedule, recurring: i["recurring"] == .bool(true), prompt: i["prompt"]?.string ?? "")
        })
    case "workflows": self = .workflows((o["runs"]?.array ?? []).compactMap(WorkflowRun.init(json:)))
    case "team": self = .team(o["team"].flatMap(TeamState.init(json:)))
    case "agent-settings":
      self = .agentSettings(model: o["model"]?.string, effort: o["effort"]?.string, permission: o["permission"]?.string)
    default: return nil
    }
  }
}

extension NormalizedHook {
  var json: JSONValue {
    .fields([
      ("events", .array(events.map(\.json))),
      (
        "permission",
        permission.map {
          .fields([
            ("tool", .string($0.tool)), ("input", .object($0.input)), ("summary", .string($0.summary)),
            ("suggestions", .array($0.suggestions)),
          ])
        }
      ),
      (
        "questions",
        questions.map {
          .array(
            $0.map { q in
              .fields([
                ("header", str(q.header)), ("question", .string(q.question)), ("multiSelect", .bool(q.multiSelect)),
                (
                  "options",
                  .array(
                    q.options.map { .fields([("label", .string($0.label)), ("description", str($0.description))]) })
                ),
              ])
            })
        }
      ),
      ("clears", .string(clears.rawValue)),
      ("usage", usage?.json),
      (
        "todoCall",
        todoCall.map { .fields([("tool", .string($0.tool)), ("input", .object($0.input)), ("response", $0.response)]) }
      ),
      ("cleared", flag(cleared)),
      (
        "bashCall",
        bashCall.map {
          .fields([
            ("command", .string($0.command)), ("dir", str($0.dir)),
            (
              "result",
              .fields([
                ("exitCode", $0.result.exitCode.map(JSONValue.number) ?? .null), ("output", .string($0.result.output)),
                ("interrupted", flag($0.result.interrupted)),
              ])
            ),
          ])
        }
      ),
      ("newTurn", flag(newTurn)),
      ("questionHold", questionHold.map { .fields([("input", .object($0))]) }),
    ])
  }
}

extension BlockedReason {
  var json: JSONValue {
    switch self {
    case .dialog(let dialog): .fields([("kind", .string("dialog")), ("dialog", .string(dialog.rawValue))])
    case .prompt: .fields([("kind", .string("prompt"))])
    }
  }
}

extension ScreenReading {
  var json: JSONValue {
    .fields([
      ("dialog", dialog.map { .string($0.rawValue) } ?? .null), ("prompt", .bool(prompt)), ("agentUi", .bool(agentUi)),
      ("blank", .bool(blank)), ("idleFooter", .bool(idleFooter)), ("askDialog", .bool(askDialog)),
    ])
  }
}

/// The SessionState fields the TS leaves undefined until they are first set, and only ever reads as true or false.
let sessionFlagsUndefinedUntilSet = ["titleRun", "programStatus", "titleAction", "dialogSeen"]

extension SessionState {
  var json: JSONValue {
    .fields([
      ("kind", .string(kind.rawValue)), ("status", .string(status.rawValue)), ("currentAction", str(currentAction)),
      ("lastEventAt", .number(lastEventAt)), ("lastActivityAt", .number(lastActivityAt)), ("viewing", .bool(viewing)),
      ("titleIdle", .bool(titleIdle)), ("toolAction", str(toolAction)), ("ended", .bool(ended)),
      ("phase", str(phase?.rawValue)), ("phaseSince", .number(phaseSince)), ("blocked", blocked?.json),
      ("hooksSeen", .bool(hooksSeen)), ("hooksSilent", .bool(hooksSilent)), ("footerSince", num(footerSince)),
      ("titleRun", flag(titleRun)), ("programStatus", flag(programStatus)), ("titleAction", flag(titleAction)),
      ("lastReply", str(lastReply)), ("finishedAt", num(finishedAt)), ("statusSince", .number(statusSince)),
      ("turnStartedAt", num(turnStartedAt)),
      (
        "asks",
        .array(
          asks.map {
            .fields([
              ("key", .string($0.key)), ("agent", .string($0.agent)), ("label", .string($0.label)),
              ("at", .number($0.at)), ("kind", str($0.kind?.rawValue)),
            ])
          })
      ),
      ("under", under.map { .fields([("status", .string($0.status.rawValue)), ("action", str($0.action))]) }),
      ("dialogSeen", flag(dialogSeen)), ("background", str(background)), ("runLine", str(runLine)),
    ])
  }
}

extension Signal {
  init?(json: JSONValue) {
    guard let type = json["type"]?.string else { return nil }
    switch type {
    case "event":
      guard let event = json["event"].flatMap(AgentEvent.init(json:)) else { return nil }
      self = .event(event)
    case "pty-exit": self = .ptyExit(code: json["code"]?.int ?? 0)
    case "title": self = .title(json["title"]?.string ?? "")
    case "program-status":
      guard let status = json["status"], let state = status["state"]?.string.flatMap(ProgramState.init(rawValue:))
      else { return nil }
      self = .programStatus(
        ProgramStatus(
          state: state, kind: status["kind"]?.string.flatMap(ProgramStatus.Kind.init(rawValue:)),
          message: status["message"]?.string))
    case "viewed": self = .viewed
    case "unviewed": self = .unviewed
    case "tick": self = .tick
    case "launch": self = .launch
    case "launch-failed": self = .launchFailed
    case "agent-marker":
      let marker = json["marker"]
      self = .agentMarker(
        marker?["type"] == .string("exit") ? .exit(code: marker?["code"]?.int ?? 0) : .missing)
    case "screen": self = .screen(json["text"]?.string ?? "")
    case "hooks-silent": self = .hooksSilent
    case "reattached": self = .reattached(exited: json["exited"] == .bool(true))
    case "opened": self = .opened
    default: return nil
    }
  }
}
