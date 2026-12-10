// Replays Vectors/pull-requests.json (src/shared/pull-requests.vectors.test.ts).
import Testing

@testable import WaviKit

@Suite struct PullRequestsTests {
  static let file = "pull-requests"
  static func cases(_ section: String) -> [VectorCase] { VectorCase.list(file, section) { _, i in "\(section) \(i)" } }
  static let constantsJSON = Vectors.load(file, as: JSONValue.self)["constants"]!

  static func each(_ c: VectorCase, _ body: (Lang, JSONValue) -> Void) {
    body(.zh, c.value["zh"]!)
    body(.en, c.value["en"]!)
  }

  @Test func constants() {
    let c = Self.constantsJSON
    #expect(PullRequests.prJsonFields == c["PR_JSON_FIELDS"]!.string!)
    let poll = c["PR_POLL"]!
    #expect(PullRequests.Poll.pendingMs == poll["pendingMs"]!.int)
    #expect(PullRequests.Poll.openMs == poll["openMs"]!.int)
    #expect(PullRequests.Poll.idleMs == poll["idleMs"]!.int)
    #expect(PullRequests.Poll.unfocusedFactor == poll["unfocusedFactor"]!.int)
    #expect(PullRequests.Poll.errorMinMs == poll["errorMinMs"]!.int)
    #expect(PullRequests.Poll.errorMaxMs == poll["errorMaxMs"]!.int)
    #expect(PullRequests.Poll.rateLimitMs == poll["rateLimitMs"]!.int)
    #expect(PullRequests.maxPrBody == c["MAX_PR_BODY"]!.int)
    #expect(PullRequests.maxCommitMessage == c["MAX_COMMIT_MESSAGE"]!.int)
    #expect(PullRequests.maxShipFiles == c["MAX_SHIP_FILES"]!.int)
    #expect(PullRequests.prTemplatePaths == c["PR_TEMPLATE_PATHS"]!.strings!)
    #expect(PullRequests.evidenceStart == c["EVIDENCE_START"]!.string!)
    #expect(PullRequests.evidenceEnd == c["EVIDENCE_END"]!.string!)
    #expect(PullRequests.DetailLimits.threads == c["PR_DETAIL_LIMITS"]!["threads"]!.int)
    #expect(PullRequests.DetailLimits.checks == c["PR_DETAIL_LIMITS"]!["checks"]!.int)
    #expect(PullRequests.prDetailsQuery == c["PR_DETAILS_QUERY"]!.string!)
    #expect(PullRequests.threadReplyCommand == c["THREAD_REPLY_COMMAND"]!.string!)
    #expect(PullRequests.threadResolveCommand == c["THREAD_RESOLVE_COMMAND"]!.string!)
    #expect(PullRequests.waviTextMark(.zh) == c["WAVI_TEXT_MARK"]!["zh"]!.string!)
    #expect(PullRequests.waviTextMark(.en) == c["WAVI_TEXT_MARK"]!["en"]!.string!)
    #expect(PullRequests.autoMergeOff(.zh) == c["AUTO_MERGE_OFF"]!["zh"]!.string!)
    #expect(PullRequests.autoMergeOff(.en) == c["AUTO_MERGE_OFF"]!["en"]!.string!)
  }

  @Test(arguments: cases("stripControl")) func stripControl(_ c: VectorCase) {
    #expect(PullRequests.stripControl(c.value["text"]!.string!) == c.value["out"]!.string!)
  }

  @Test(arguments: cases("summarizeChecks")) func summarizeChecks(_ c: VectorCase) {
    Self.each(c) { lang, out in
      #expect(PullRequests.summarizeChecks(c.value["rollup"]!, lang: lang).json == out)
    }
  }

  @Test(arguments: cases("checkEntries")) func checkEntries(_ c: VectorCase) {
    Self.each(c) { lang, out in
      let entries = PullRequests.checkEntries(c.value["rollup"]!, limit: c.value["limit"]!.int!, lang: lang)
      #expect(JSONValue.array(entries.map(\.json)) == out)
    }
  }

  @Test(arguments: cases("pickPullRequest")) func pickPullRequest(_ c: VectorCase) {
    Self.each(c) { lang, out in
      let pr = PullRequests.pickPullRequest(c.value["raw"]!, headOwner: c.value["headOwner"]?.string, lang: lang)
      #expect(pr?.json ?? .null == out)
    }
  }

  @Test(arguments: cases("repoFromRemoteUrl")) func repoFromRemoteUrl(_ c: VectorCase) {
    #expect(PullRequests.repoFromRemoteUrl(c.value["url"]!.string!)?.json ?? .null == c.value["out"]!)
  }

  @Test(arguments: cases("repoArg")) func repoArg(_ c: VectorCase) {
    #expect(PullRequests.repoArg(GitHubRepo(json: c.value["repo"]!)) == c.value["out"]!.string!)
  }

  @Test(arguments: cases("ghResolvedRemote")) func ghResolvedRemote(_ c: VectorCase) {
    #expect(PullRequests.ghResolvedRemote(c.value["text"]!.string!) == c.value["out"]!.string)
  }

  @Test(arguments: cases("nextPollDelay")) func nextPollDelay(_ c: VectorCase) {
    let pr = c.value["pr"]!.orNil.map(PullRequestInfo.init(json:))
    let delay = PullRequests.nextPollDelay(
      pr: pr, focused: c.value["focused"]!.bool!, failures: c.value["failures"]!.int!)
    #expect(delay == c.value["out"]!.int)
  }

  @Test(arguments: cases("ghOutputs")) func ghOutputs(_ c: VectorCase) {
    let text = c.value["text"]!.string!
    #expect(PullRequests.isRateLimited(text) == c.value["rateLimited"]!.bool!)
    #expect(PullRequests.isSignedOut(text) == c.value["signedOut"]!.bool!)
  }

  @Test(arguments: cases("parsePrTargets")) func parsePrTargets(_ c: VectorCase) {
    let out = PullRequests.parsePrTargets(c.value["raw"]!).map { JSONValue.array($0.map(\.json)) }
    #expect(out ?? .null == c.value["out"]!)
  }

  @Test(arguments: cases("parsePrTarget")) func parsePrTarget(_ c: VectorCase) {
    #expect(PullRequests.parsePrTarget(c.value["raw"]!)?.json ?? .null == c.value["out"]!)
  }

  @Test(arguments: cases("parsePrCreateRequest")) func parsePrCreateRequest(_ c: VectorCase) {
    #expect(PullRequests.parsePrCreateRequest(c.value["raw"]!)?.json ?? .null == c.value["out"]!)
  }

  @Test(arguments: cases("parsePrCloseRequest")) func parsePrCloseRequest(_ c: VectorCase) {
    #expect(PullRequests.parsePrCloseRequest(c.value["raw"]!)?.json ?? .null == c.value["out"]!)
  }

  @Test(arguments: cases("parsePrMergeRequest")) func parsePrMergeRequest(_ c: VectorCase) {
    #expect(PullRequests.parsePrMergeRequest(c.value["raw"]!)?.json ?? .null == c.value["out"]!)
  }

  @Test(arguments: cases("isFullSha")) func isFullSha(_ c: VectorCase) {
    #expect(PullRequests.isFullSha(c.value["value"]!.string!) == c.value["out"]!.bool!)
  }

  @Test(arguments: cases("commitMessage")) func commitMessage(_ c: VectorCase) {
    let text = c.value["text"]!.string!
    #expect(PullRequests.commitMessage(text) == c.value["out"]!.string!)
    #expect(PullRequests.commitSubject(text) == c.value["subject"]!.string!)
  }

  @Test(arguments: cases("parsePrCommitRequest")) func parsePrCommitRequest(_ c: VectorCase) {
    #expect(PullRequests.parsePrCommitRequest(c.value["raw"]!)?.json ?? .null == c.value["out"]!)
  }

  @Test(arguments: cases("parseStatusZ")) func parseStatusZ(_ c: VectorCase) {
    let files = PullRequests.parseStatusZ(c.value["out"]!.string!)
    #expect(JSONValue.array(files.map(\.json)) == c.value["files"]!)
  }

  @Test(arguments: cases("evidenceBlock")) func evidenceBlock(_ c: VectorCase) {
    #expect(PullRequests.evidenceBlock(checks: c.value["checks"]!.string) == c.value["out"]!.string!)
  }

  @Test(arguments: cases("withEvidence")) func withEvidence(_ c: VectorCase) {
    let out = PullRequests.withEvidence(c.value["body"]!.string!, c.value["block"]!.string!)
    #expect(out == c.value["out"]!.string!)
  }

  @Test(arguments: cases("prTitle")) func prTitle(_ c: VectorCase) {
    let out = PullRequests.prTitle(c.value["title"]!.string!, branch: c.value["branch"]!.string!)
    #expect(out == c.value["out"]!.string!)
  }

  @Test(arguments: cases("prBody")) func prBody(_ c: VectorCase) {
    Self.each(c) { lang, out in
      #expect(PullRequests.prBody(c.value["subjects"]!.strings!, lang: lang) == out.string!)
    }
  }

  @Test(arguments: cases("parseCreatedUrl")) func parseCreatedUrl(_ c: VectorCase) {
    let out = PullRequests.parseCreatedUrl(c.value["stdout"]!.string!).map {
      JSONValue.object(["url": .string($0.url), "number": $0.number.map { .number(Double($0)) } ?? .null])
    }
    #expect(out ?? .null == c.value["out"]!)
  }

  @Test(arguments: cases("prStateLabel")) func prStateLabel(_ c: VectorCase) {
    let state = PrState(rawValue: c.value["state"]!.string!)!
    Self.each(c) { lang, out in #expect(PullRequests.prStateLabel(state, lang: lang) == out.string!) }
  }

  @Test(arguments: cases("checksLabel")) func checksLabel(_ c: VectorCase) {
    let checks = ChecksSummary(json: c.value["checks"]!)
    Self.each(c) { lang, out in #expect(PullRequests.checksLabel(checks, lang: lang) == out.string!) }
  }

  @Test(arguments: cases("prDescription")) func prDescription(_ c: VectorCase) {
    let pr = PullRequestInfo(json: c.value["pr"]!)
    Self.each(c) { lang, out in #expect(PullRequests.prDescription(pr, lang: lang) == out.string!) }
  }

  @Test(arguments: cases("repoMergeMethods")) func repoMergeMethods(_ c: VectorCase) {
    let out = PullRequests.repoMergeMethods(c.value["repo"]!.object!)
    let json = JSONValue.object([
      "methods": .array(out.methods.map { .string($0.rawValue) }), "defaultMethod": .string(out.defaultMethod.rawValue),
    ])
    #expect(json == c.value["out"]!)
  }

  @Test(arguments: cases("parsePrDetails")) func parsePrDetails(_ c: VectorCase) {
    Self.each(c) { lang, out in
      #expect(PullRequests.parsePrDetails(c.value["raw"]!, lang: lang)?.json ?? .null == out)
    }
  }

  @Test(arguments: cases("mergeBlockers")) func mergeBlockers(_ c: VectorCase) {
    let pr = PullRequestInfo(json: c.value["pr"]!)
    let method = MergeMethod(rawValue: c.value["method"]!.string!)!
    let when = c.value["when"]!.string.flatMap(PrMergeRequest.When.init(rawValue:))
    Self.each(c) { lang, out in
      let blockers = PullRequests.mergeBlockers(
        pr: pr, method: method, remoteAhead: c.value["remoteAhead"]!.bool!, when: when, lang: lang)
      #expect(blockers == out.strings!)
    }
  }

  @Test(arguments: cases("mergeArgs")) func mergeArgs(_ c: VectorCase) {
    let args = PullRequests.mergeArgs(
      GitHubRepo(json: c.value["repo"]!), number: c.value["number"]!.int!,
      method: MergeMethod(rawValue: c.value["method"]!.string!)!, headOid: c.value["headOid"]!.string!,
      auto: c.value["auto"]!.bool!)
    #expect(args == c.value["out"]!.strings!)
  }

  @Test(arguments: cases("threadReplyRules")) func threadReplyRules(_ c: VectorCase) {
    Self.each(c) { lang, out in
      #expect(PullRequests.threadReplyRules(agent: c.value["agent"]!.string, lang: lang) == out.string!)
    }
  }

  @Test(arguments: cases("livePr")) func livePr(_ c: VectorCase) {
    let status = c.value["status"]!.orNil.map(PrStatus.init(json:))
    #expect(PullRequests.livePr(status)?.json ?? .null == c.value["live"]!)
    #expect(PullRequests.unpushedOf(status) == c.value["unpushed"]!.bool!)
  }
}
