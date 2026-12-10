// Replays Vectors/git-button.json (src/shared/git-button.vectors.test.ts): the button's state for the TS tests' inputs
// and a grid over them, its texts, the facts it is read from, and the hand-off texts.
import Testing

@testable import WaviKit

@Suite struct GitButtonTests {
  static let file = "git-button"
  static let json = Vectors.load(file, as: JSONValue.self).expandingRuns
  static let steps = json["steps"]!.array!
  static func cases(_ section: String) -> [VectorCase] { VectorCase.list(file, section) { _, i in "\(section) \(i)" } }

  static func each(_ c: VectorCase, _ body: (Lang, JSONValue) -> Void) {
    body(.zh, c.value["zh"]!)
    body(.en, c.value["en"]!)
  }

  @Test func constants() {
    let c = Self.json["constants"]!
    #expect(GitButton.items.map(\.rawValue) == c["GIT_ITEMS"]!.strings!)
    #expect(GitHandoff.maxPromptChars == c["MAX_PROMPT_CHARS"]!.int)
    #expect(GitHandoff.asData(.zh) == c["AS_DATA"]!["zh"]!.string!)
    #expect(GitHandoff.asData(.en) == c["AS_DATA"]!["en"]!.string!)
    #expect(PullRequests.waviTextMark(.zh) == c["WAVI_TEXT_MARK"]!["zh"]!.string!)
    #expect(PullRequests.waviTextMark(.en) == c["WAVI_TEXT_MARK"]!["en"]!.string!)
  }

  @Test(arguments: [Lang.zh, .en]) func texts(_ lang: Lang) {
    let expected = Self.json["texts"]![lang == .zh ? "zh" : "en"]!.object!
    let t = GitText(lang)
    let plain: [String: String] = [
      "checking": t.checking, "ghMissingMerge": t.ghMissingMerge, "ghSignedOutMerge": t.ghSignedOutMerge,
      "onBase": t.onBase, "noProject": t.noProject, "noAgent": t.noAgent, "diverged": t.diverged,
      "remoteAhead": t.remoteAhead, "nothingToCommit": t.nothingToCommit, "noTicked": t.noTicked,
      "commitFirst": t.commitFirst, "noRemotePush": t.noRemotePush, "noRemotePull": t.noRemotePull,
      "neverPushed": t.neverPushed, "remoteHasNothing": t.remoteHasNothing, "nothingToPush": t.nothingToPush,
      "notGitHub": t.notGitHub, "ghMissing": t.ghMissing, "ghSignedOut": t.ghSignedOut,
      "nothingToReview": t.nothingToReview, "nothingToMerge": t.nothingToMerge, "noPr": t.noPr, "draftPr": t.draftPr,
      "prRemoteAhead": t.prRemoteAhead,
    ]
    func op(_ v: JSONValue) -> GitOperation { GitOperation(rawValue: v.string!)! }
    let functions: [String: ([JSONValue]) -> String] = [
      "operation": { t.operation(op($0[0])) },
      "operationConflicts": { t.operationConflicts(op($0[0]), $0[1].int!) },
      "pushBaseFirst": { t.pushBaseFirst($0[0].string!) },
      "baseConflicts": { t.baseConflicts($0[0].string!, $0[1].int!) },
      "prConflicts": { t.prConflicts($0[0].string!) },
      "baseHasNothing": { t.baseHasNothing($0[0].string!) },
      "hasPr": { t.hasPr($0[0].int!) },
      "nothingNewer": { t.nothingNewer($0[0].string!) },
    ]
    #expect(Set(expected.keys) == Set(plain.keys).union(functions.keys))
    for (key, value) in expected {
      if let text = value.string {
        #expect(plain[key] == text, "\(key)")
      } else {
        for call in value.array! {
          #expect(functions[key]?(call["args"]!.array!) == call["out"]!.string!, "\(key) \(call["args"]!)")
        }
      }
    }
  }

  @Test(arguments: cases("gitButton")) func gitButton(_ c: VectorCase) {
    let facts = GitFacts(json: c.value["input"]!)
    let divergedAt = c.value["divergedAt"]!.string
    Self.each(c) { lang, out in
      #expect(GitButton.state(facts, divergedAt: divergedAt, lang: lang).packed(Self.steps) == out)
    }
  }

  @Test(arguments: cases("withApproval")) func withApproval(_ c: VectorCase) {
    let state = GitButtonState(packed: c.value["state"]!, steps: Self.steps)
    Self.each(c) { lang, out in
      #expect(GitButton.withApproval(state, issue: c.value["issue"]!.int, lang: lang).packed(Self.steps) == out)
    }
  }

  @Test(arguments: cases("gitStepOf")) func gitStepOf(_ c: VectorCase) {
    let state = GitButtonState(packed: c.value["state"]!, steps: Self.steps)
    for (id, out) in c.value["out"]!.object! {
      #expect(GitButton.stepOf(state, GitStepId(rawValue: id)!)?.json ?? .null == out, "\(id)")
    }
  }

  @Test(arguments: cases("gitInputFrom")) func gitInputFrom(_ c: VectorCase) {
    let s = c.value["sources"]!
    let facts = GitButton.inputFrom(
      preflight: s["preflight"]!.orNil.map(ShipPreflight.init(json:)),
      remembered: s["remembered"]?.string.flatMap(ShipExitKind.init(rawValue:)),
      prStatus: s["prStatus"]?.orNil.map(PrStatus.init(json:)), changes: GitChangeList(json: s["changes"]!),
      isMain: s["isMain"]!.bool!, projectRoot: s["projectRoot"]?.string,
      gh: s["gh"]?.string.flatMap(GhState.init(rawValue:)), agent: s["agent"]?.string,
      sessions: s["sessions"]?.array?.map { SessionStatus(rawValue: $0["status"]!.string!)! } ?? [],
      radarConflicts: s["radarConflicts"]?.orNil?.strings, ticked: s["ticked"]?.int)
    #expect(facts == GitFacts(json: c.value["out"]!))
  }

  @Test(arguments: cases("withoutUndonePr")) func withoutUndonePr(_ c: VectorCase) {
    let out = GitButton.withoutUndonePr(
      GitFacts(json: c.value["facts"]!), undone: c.value["undone"]!.int,
      status: c.value["status"]!.orNil.map(PrStatus.init(json:)))
    #expect(out.facts == GitFacts(json: c.value["out"]!["facts"]!))
    #expect(out.stale == c.value["out"]!["stale"]!.bool!)
  }

  @Test(arguments: cases("reviewText")) func reviewText(_ c: VectorCase) {
    let kind = AgentKind(rawValue: c.value["kind"]!.string!)!
    let ui = c.value["ui"]!.string.flatMap(SessionUi.init(rawValue:))
    Self.each(c) { lang, out in
      #expect(GitButton.reviewText(kind: kind, ui: ui, base: c.value["base"]!.string!, lang: lang) == out.string!)
    }
  }

  @Test(arguments: cases("onOwnBase")) func onOwnBase(_ c: VectorCase) {
    let out = GitButton.onOwnBase(
      isMain: c.value["isMain"]!.bool!, branch: c.value["branch"]!.string, base: c.value["base"]!.string)
    #expect(out == c.value["out"]!.bool!)
  }

  @Test(arguments: cases("shellWord")) func shellWord(_ c: VectorCase) {
    #expect(GitHandoff.shellWord(c.value["name"]!.string!) == c.value["out"]!.string)
  }

  @Test(arguments: cases("branchArg")) func branchArg(_ c: VectorCase) {
    let out = GitHandoff.branchArg(c.value["name"]!.string!, words: c.value["words"]!.string!)
    #expect(out == c.value["out"]!.string!)
  }

  @Test(arguments: cases("baseArg")) func baseArg(_ c: VectorCase) {
    Self.each(c) { lang, out in
      let arg = GitHandoff.baseArg(c.value["base"]!.string!, baseRef: c.value["baseRef"]!.string, lang: lang)
      #expect(arg == out.string!)
    }
  }

  @Test(arguments: cases("conflictReason")) func conflictReason(_ c: VectorCase) {
    Self.each(c) { lang, out in
      #expect(GitHandoff.conflictReason(c.value["type"]!.string!, lang: lang) == out.string!)
    }
  }

  @Test(arguments: cases("oneLine")) func oneLine(_ c: VectorCase) {
    let text = c.value["text"]!.string!
    let out = c.value["max"]!.int.map { GitHandoff.oneLine(text, max: $0) } ?? GitHandoff.oneLine(text)
    #expect(out == c.value["out"]!.string!)
  }

  @Test(arguments: cases("rebaseInstruction")) func rebaseInstruction(_ c: VectorCase) {
    let i = c.value["input"]!
    Self.each(c) { lang, out in
      let text = GitHandoff.rebaseInstruction(
        base: i["base"]!.string!, branch: i["branch"]!.string!, behind: i["behind"]!.int,
        conflicts: i["conflicts"]!.array!.map(ConflictFile.init(json:)), uncommitted: i["uncommitted"]!.bool!,
        handoff: i["handoff"]!.bool!, baseRef: i["baseRef"]!.string, lang: lang)
      #expect(text == out.string!)
    }
  }

  @Test(arguments: cases("mergeConflictPrompt")) func mergeConflictPrompt(_ c: VectorCase) {
    let i = c.value["input"]!
    Self.each(c) { lang, out in
      let text = GitHandoff.mergeConflictPrompt(
        base: i["base"]!.string!, branch: i["branch"]!.string!,
        conflicts: i["conflicts"]!.array!.map(ConflictFile.init(json:)), lang: lang)
      #expect(text == out.string!)
    }
  }

  @Test(arguments: cases("agentHandoffPrompt")) func agentHandoffPrompt(_ c: VectorCase) {
    let handoff = AgentHandoff(json: c.value["handoff"]!)
    Self.each(c) { lang, out in #expect(GitHandoff.agentHandoffPrompt(handoff, lang: lang) == out.string!) }
  }

  @Test(arguments: cases("divergedPrompt")) func divergedPrompt(_ c: VectorCase) {
    let i = c.value["input"]!
    Self.each(c) { lang, out in
      let text = GitHandoff.divergedPrompt(branch: i["branch"]!.string!, remote: i["remote"]!.string!, lang: lang)
      #expect(text == out.string!)
    }
  }

  @Test(arguments: cases("archiveBlocker")) func archiveBlocker(_ c: VectorCase) {
    let sessions = c.value["sessions"]!.array!.map { SessionStatus(rawValue: $0["status"]!.string!)! }
    Self.each(c) { lang, out in
      #expect(Archive.archiveBlocker(sessions, isMain: c.value["isMain"]!.bool!, lang: lang) == out.string)
    }
  }
}
