// Replays Vectors/batch-actions.json (src/shared/batch-actions.vectors.test.ts): who 发送消息… reaches, the button, the
// recipients, the confirmation and the result line, in both languages.
import Testing

@testable import WaviKit

@Suite struct BatchActionsTests {
  static let file = "batch-actions"
  static let vectors = Vectors.load(file, as: JSONValue.self).expandingRuns

  static func cases(_ section: String) -> [VectorCase] { VectorCase.list(file, section) { _, i in "\(section) \(i)" } }

  static func candidate(_ v: JSONValue) -> BatchActions.Candidate {
    BatchActions.Candidate(
      id: v["id"]!.string!, kind: AgentKind(rawValue: v["kind"]!.string!)!, title: v["title"]!.string!,
      status: SessionStatus(rawValue: v["status"]!.string!)!, phase: v["phase"]?.string.flatMap(AgentPhase.init))
  }

  @Test(arguments: cases("plan")) func plan(_ c: VectorCase) {
    let candidates = c.value["candidates"]!.array!.map(Self.candidate)
    let texts = Self.vectors["texts"]!.strings!
    for (lang, key) in [(Lang.zh, "zh"), (.en, "en")] {
      let out = c.value[key]!
      let plan = BatchActions.sendPlan(candidates, lang: lang)
      #expect(plan.targets.map(\.id) == out["targets"]!.strings!)
      #expect(plan.skipped.map(\.candidate.id) == out["skipped"]!.array!.map { $0["id"]!.string! })
      #expect(plan.skipped.map(\.reason) == out["skipped"]!.array!.map { $0["reason"]!.string! })
      #expect(BatchActions.sendLabel(plan.targets.count, lang: lang) == out["label"]!.string!)
      #expect(BatchActions.skippedText(plan, lang: lang) == out["skippedText"]!.string)
      #expect(BatchActions.recipientsLine(plan, lang: lang) == out["recipients"]!.string!)
      for (text, want) in zip(texts, out["confirmation"]!.array!) {
        let got = BatchActions.sendConfirmation(plan, text: text, lang: lang)
        let expected =
          want == .null
          ? nil
          : ConfirmOptions(
            message: want["message"]!.string!, detail: want["detail"]?.string,
            confirmLabel: want["confirmLabel"]!.string!,
            cancelLabel: want["cancelLabel"]?.string)
        #expect(got == expected, "\(lang) \(text.prefix(20))")
      }
    }
  }

  @Test(arguments: cases("result")) func result(_ c: VectorCase) {
    let failures = c.value["failures"]!.array!.map {
      BatchActions.Failure(title: $0["title"]!.string!, message: $0["message"]!.string!)
    }
    for (lang, key) in [(Lang.zh, "zh"), (.en, "en")] {
      let out = BatchActions.sendResultText(done: c.value["done"]!.int!, failures: failures, lang: lang)
      #expect(out == c.value[key]!.string!)
    }
  }

  @Test func maxText() { #expect(BatchActions.maxText == Self.vectors["maxText"]!.int!) }
}
