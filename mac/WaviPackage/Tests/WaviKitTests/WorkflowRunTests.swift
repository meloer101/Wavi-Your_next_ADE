// Replays Vectors/workflows.json (src/main/hooks/workflows.vectors.test.ts): a run read from Claude's snapshot and from
// its journal, the Workflow call's result, the id checks, and what the card and the sidebar draw of a run.
import Testing

@testable import WaviKit

private let snapshotCases = VectorCase.list("workflows", "snapshot") { _, i in "snapshot \(i)" }
private let journalCases = VectorCase.list("workflows", "journal") { _, i in "journal \(i)" }
private let launchedCases = VectorCase.list("workflows", "launched") { _, i in "launched \(i)" }
private let runIdCases = VectorCase.list("workflows", "runId") { v, i in "runId \(i): \(v["id"]?.string ?? "")" }
private let taskIdCases = VectorCase.list("workflows", "taskId") { v, i in "taskId \(i): \(v["id"]?.string ?? "")" }
private let viewCases = VectorCase.list("workflows", "views") { _, i in "views \(i)" }
private let tokenCases = VectorCase.list("workflows", "tokens") { v, i in "tokens \(i)" }

private func phasesJSON(_ phases: [WorkflowPhase]) -> JSONValue {
  .array(phases.map { .fields([("title", .string($0.title)), ("detail", $0.detail.map(JSONValue.string))]) })
}

private func phases(_ value: JSONValue?) -> [WorkflowPhase]? {
  value?.array?.map { WorkflowPhase(title: $0["title"]!.string!, detail: $0["detail"]?.string) }
}

@Suite struct WorkflowRunTests {
  @Test(arguments: snapshotCases) func snapshot(_ c: VectorCase) {
    let run = OrderedJSON.parse(c.value["text"]!.string!).flatMap(Workflows.runFromSnapshot)
    #expect(run?.json ?? .null == c.value["out"]!)
  }

  @Test(arguments: journalCases) func journal(_ c: VectorCase) {
    let run = Workflows.runFromJournal(
      c.value["text"]!.string!, runId: c.value["runId"]!.string!, name: c.value["name"]?.string,
      phases: phases(c.value["phases"]) ?? [])
    #expect(run.json == c.value["out"]!)
  }

  @Test(arguments: launchedCases) func launched(_ c: VectorCase) {
    let out = Workflows.launchedRun(c.value["payload"]!).map { l in
      JSONValue.fields([
        ("runId", .string(l.runId)), ("name", l.name.map(JSONValue.string)),
        ("toolUseId", l.toolUseId.map(JSONValue.string)), ("phases", phasesJSON(l.phases)),
      ])
    }
    #expect(out ?? .null == c.value["out"]!)
  }

  @Test(arguments: runIdCases) func runId(_ c: VectorCase) {
    #expect(Workflows.isRunId(c.value["id"]!.string!) == c.value["out"]!.bool!)
  }

  @Test(arguments: taskIdCases) func taskId(_ c: VectorCase) {
    #expect(Workflows.isGuiTaskId(c.value["id"]!.string!) == c.value["out"]!.bool!)
  }

  @Test(arguments: viewCases) func views(_ c: VectorCase) throws {
    let run = try #require(WorkflowRun(json: c.value["run"]!))
    let views = Workflows.phaseViews(run, now: c.value["now"]!.number!)
    let json = JSONValue.array(
      views.map {
        .fields([
          ("title", .string($0.title)), ("done", .number(Double($0.done))), ("total", .number(Double($0.total))),
          ("state", .string($0.state.rawValue)), ("ms", $0.ms.map(JSONValue.number)),
        ])
      })
    #expect(json == c.value["phases"]!)
    let counts = Workflows.counts(run)
    #expect(
      JSONValue.object([
        "running": .number(Double(counts.running)), "queued": .number(Double(counts.queued)),
        "done": .number(Double(counts.done)), "failed": .number(Double(counts.failed)),
      ]) == c.value["counts"]!)
    #expect(Workflows.outcome(run).rawValue == c.value["outcome"]!.string!)
    #expect(run.isLive == c.value["live"]!.bool!)
  }

  @Test(arguments: tokenCases) func tokens(_ c: VectorCase) {
    #expect(Workflows.tokenLabel(c.value["tokens"]!.number!) == c.value["out"]!.string!)
  }
}
