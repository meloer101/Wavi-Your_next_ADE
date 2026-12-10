// Replays Vectors/limit-resume.json (src/shared/limit-resume.vectors.test.ts): which sessions a plan limit stopped, the
// decision at each look, the screen reading, typed input, and the copy in two zones and both languages.
import Foundation
import Testing

@testable import WaviKit

private let file = Vectors.load("limit-resume", as: JSONValue.self)
private let now = file["now"]!.n
private let plain = file["plain"]!

extension StopView {
  init(json: JSONValue) {
    self.init(
      kind: AgentKind(rawValue: json["kind"]!.string!)!, status: SessionStatus(rawValue: json["status"]!.string!)!,
      phase: json["phase"]?.string.flatMap(AgentPhase.init(rawValue:)), finishedAt: json["finishedAt"]?.number,
      turnStartedAt: json["turnStartedAt"]?.number)
  }
}

extension StopFailure {
  init?(json: JSONValue?) {
    guard let json else { return nil }
    self.init(reason: json["reason"]?.string, message: json["message"]?.string)
  }
}

extension ResumeDecision {
  var json: JSONValue {
    switch self {
    case .wait(let at, let refresh):
      .fields([("kind", .string("wait")), ("at", .number(at)), ("refresh", .bool(refresh))])
    case .postpone(let resetsAt): .fields([("kind", .string("postpone")), ("resetsAt", .number(resetsAt))])
    case .send: .fields([("kind", .string("send"))])
    case .cancel: .fields([("kind", .string("cancel"))])
    case .hold(let reason): .fields([("kind", .string("hold")), ("reason", .string(reason.rawValue))])
    }
  }
}

@Suite struct LimitResumeTests {
  @Test func timing() {
    let t = plain["timing"]!
    #expect(LimitResume.timing.marginMs == t["marginMs"]!.n)
    #expect(LimitResume.timing.freshWaitMs == t["freshWaitMs"]!.n)
    #expect(LimitResume.timing.pollMs == t["pollMs"]!.n)
  }

  @Test func stops() {
    for v in plain["stopped"]!.array! {
      let out = LimitResume.stoppedLikeLimit(StopView(json: v["session"]!), failure: StopFailure(json: v["failure"]))
      #expect(out == v["out"]!.bool, "\(v["name"]!)")
    }
    for v in plain["binding"]!.array! {
      let out = LimitResume.bindingWindows(
        v["usage"].flatMap(VendorUsage.init(json:)), message: v["message"]?.string, now: now)
      #expect(JSONValue.array(out.map(\.json)) == v["out"]!, "\(v["name"]!) \(v["message"] ?? .null)")
    }
    for v in plain["limitStop"]!.array! {
      let stop = LimitResume.limitStop(
        StopView(json: v["session"]!), failure: StopFailure(json: v["failure"]), offPlan: v["offPlan"]!.bool!,
        usage: v["usage"].flatMap(VendorUsage.init(json:)), now: now)
      let json = stop.map {
        JSONValue.fields([("vendor", .string($0.vendor.rawValue)), ("resetsAt", .number($0.resetsAt))])
      }
      #expect((json ?? .null) == v["out"]!, "\(v["name"]!)")
    }
  }

  @Test func screens() {
    for v in plain["screens"]!.array! {
      let out = LimitResume.resumeScreen(AgentKind(rawValue: v["kind"]!.string!)!, viewport: v["viewport"]!.string!)
      #expect(out.rawValue == v["out"]!.string, "\(v["name"]!)")
    }
  }

  @Test func decisions() {
    for v in plain["decisions"]!.array! {
      let c = v["check"]!
      let check = ResumeCheck(
        now: c["now"]!.n, stopped: c["stopped"]!.bool!, usage: c["usage"].flatMap(VendorUsage.init(json:)),
        message: c["message"]?.string, screen: ResumeScreen(rawValue: c["screen"]!.string!)!)
      #expect(LimitResume.decide(v["resetsAt"]!.n, check).json == v["out"]!, "\(v["name"]!)")
    }
  }

  @Test func theEchoIsOneMoreThanBefore() {
    let old = "❯ 继续\n⏺ You've hit your limit\n❯ "
    let before = LimitResume.promptCount("继续", screen: old)
    #expect(before == 1)
    // The 继续 already on screen is not the paste's echo; the new one on the input line is.
    #expect(LimitResume.promptCount("继续", screen: old + "继续") == before + 1)
    // Only the bottom lines count: one far above the input line is not on the screen's tail.
    let far = "继续\n" + Array(repeating: "x", count: 12).joined(separator: "\n") + "\n❯ "
    #expect(LimitResume.promptCount("继续", screen: far) == 0)
    #expect(LimitResume.promptCount("", screen: old) == 0)
  }

  @Test func typed() {
    for v in plain["typed"]!.array! {
      #expect(LimitResume.isTypedInput(v["data"]!.string!) == v["out"]!.bool, "\(v["data"]!)")
    }
  }

  @Test func copy() {
    for z in file["zones"]!.array! {
      let zone = TimeZone(identifier: z["zone"]!.string!)!
      for l in z["langs"]!.array! {
        let lang: Lang = l["lang"]!.string == "en" ? .en : .zh
        let tag = "\(z["zone"]!.string!) \(l["lang"]!.string!)"
        #expect(LimitResume.prompt(lang) == l["prompt"]!.string, "\(tag)")
        #expect(LimitResume.buttonLabel(lang) == l["button"]!.string, "\(tag)")
        for c in l["copy"]!.array! {
          let resetsAt = c["resetsAt"]!.n
          #expect(LimitResume.armedLabel(resetsAt, now: now, zone: zone, lang: lang) == c["armed"]!.string, "\(tag)")
          #expect(LimitResume.hint(resetsAt, now: now, zone: zone, lang: lang) == c["hint"]!.string, "\(tag)")
          for (i, vendor) in [CliAgent.claude, .codex].enumerated() {
            let note = LimitResume.stopNote(
              LimitStop(vendor: vendor, resetsAt: resetsAt), now: now, zone: zone, lang: lang)
            #expect(note == c["notes"]!.array![i].string, "\(tag)")
          }
        }
        for h in l["holds"]!.array! {
          let out = LimitResume.holdText(
            HoldReason(rawValue: h["reason"]!.string!)!, vendor: CliAgent(rawValue: h["vendor"]!.string!)!, lang: lang)
          #expect(out == h["out"]!.string, "\(tag) \(h["reason"]!)")
        }
      }
    }
  }
}
