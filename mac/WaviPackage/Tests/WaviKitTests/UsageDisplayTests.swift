// Replays Vectors/usage-display.json (src/shared/usage-display.vectors.test.ts): selecting and formatting plan usage and
// context, and reading Codex's rollout, in two zones and both languages.
import Foundation
import Testing

@testable import WaviKit

private let file = Vectors.load("usage-display", as: JSONValue.self)
private let now = file["now"]!.n
private let plain = file["plain"]!

private func windows(_ list: [UsageWindow]) -> JSONValue { .array(list.map(\.json)) }

private func lang(_ value: JSONValue) -> Lang { value.string == "en" ? .en : .zh }

@Suite struct UsageDisplayTests {
  @Test func selection() {
    for v in plain["usages"]!.array! {
      let usage = VendorUsage(json: v["usage"]!)!
      #expect(windows(UsageDisplay.liveWindows(usage, now: now)) == v["live"]!, "\(v["name"]!)")
      #expect((UsageDisplay.topWindow(usage, now: now)?.json ?? .null) == v["top"]!, "\(v["name"]!)")
    }
    let all = [2, 0, 4].map { VendorUsage(json: plain["usages"]!.array![$0]["usage"]!)! }
    for v in plain["orderVendors"]!.array! {
      let out = UsageDisplay.orderVendors(
        all, current: v["current"]!.string.flatMap(CliAgent.init(rawValue:)), now: now)
      #expect(JSONValue.array(out.map { .string($0.vendor.rawValue) }) == v["out"]!)
    }
    for v in plain["orderByTightest"]!.array! {
      var usage: [CliAgent: VendorUsage] = [:]
      for u in v["usage"]!.array! { usage[VendorUsage(json: u)!.vendor] = VendorUsage(json: u)! }
      let out = UsageDisplay.orderByTightest([.codex, .claude], usage: usage, now: now)
      #expect(JSONValue.array(out.map { .string($0.rawValue) }) == v["out"]!)
    }
  }

  /// A row's reset: the clock it comes back at once used up, else the reset (UsageRows.tsx; both parts are vectored).
  @Test func windowReset() {
    let zone = TimeZone(identifier: "Asia/Shanghai")!
    let reset = now + 2 * 3_600_000
    let used = UsageWindow(minutes: 300, percent: 100, resetsAt: reset)
    let open = UsageWindow(minutes: 300, percent: 40, resetsAt: reset)
    let clock = UsageDisplay.formatClock(reset, now: now, zone: zone, lang: .zh)
    #expect(UsageDisplay.windowReset(used, now: now, zone: zone, lang: .zh) == "\(clock) 恢复")
    #expect(UsageDisplay.windowReset(used, now: now, zone: zone, lang: .en) == "resets \(clock)")
    #expect(
      UsageDisplay.windowReset(open, now: now, zone: zone, lang: .zh)
        == UsageDisplay.formatReset(reset, now: now, zone: zone, lang: .zh))
    #expect(UsageDisplay.windowReset(UsageWindow(minutes: 300, percent: 40), now: now, lang: .zh) == nil)
  }

  @Test func numbers() {
    for v in plain["windowShort"]!.array! {
      #expect(UsageDisplay.windowShort(v["minutes"]!.n) == v["out"]!.string)
    }
    for v in plain["formatTokens"]!.array! {
      #expect(UsageDisplay.formatTokens(v["count"]!.n) == v["out"]!.string, "\(v["count"]!)")
    }
    for v in plain["contexts"]!.array! {
      let context = ContextUsage(json: v["context"]!)!
      #expect(UsageDisplay.contextHigh(context) == v["high"]!.bool, "\(v)")
      #expect(UsageDisplay.contextMark(context) == v["mark"]!.n, "\(v)")
    }
    for v in plain["plans"]!.array! {
      #expect(UsageDisplay.planLabel(v["plan"]!.string!) == v["out"]!.string, "\(v["plan"]!)")
    }
  }

  @Test func paces() {
    for v in plain["paces"]!.array! {
      let w = UsageWindow(json: v["window"]!)
      let pace = UsageDisplay.windowPace(w, now: now)
      let paceJSON = JSONValue.fields([
        ("exhausted", .bool(pace.exhausted)), ("elapsed", pace.elapsed.map(JSONValue.number)),
        ("runsOutAt", pace.runsOutAt.map(JSONValue.number)),
      ])
      #expect(paceJSON == v["pace"]!, "\(v["window"]!)")
      let bar = UsageDisplay.paceBar(w, now: now)
      let barJSON = JSONValue.fields([
        ("used", .number(bar.used)), ("over", .number(bar.over)), ("pace", bar.pace.map(JSONValue.number)),
        ("ahead", .bool(bar.ahead)), ("exhausted", .bool(bar.exhausted)),
      ])
      #expect(barJSON == v["bar"]!, "\(v["window"]!)")
    }
    for v in plain["gauges"]!.array! {
      let gauge = UsageDisplay.tickGauge(v["percent"]!.n, mark: v["mark"]?.number)
      let json = JSONValue.fields([
        ("filled", .number(Double(gauge.filled))), ("mark", gauge.mark.map { .number(Double($0)) }),
      ])
      #expect(json == v["out"]!, "\(v)")
    }
  }

  @Test func codexRollout() {
    for v in plain["codexTokenCount"]!.array! {
      #expect(UsageDisplay.parseCodexTokenCount(v["payload"], at: now).json == v["out"]!, "\(v["name"]!)")
    }
    for v in plain["lastCodexTokenCount"]!.array! {
      #expect(UsageDisplay.lastCodexTokenCount(v["text"]!.string!, at: now).json == v["out"]!, "\(v["name"]!)")
    }
  }

  @Test func text() {
    for z in file["zones"]!.array! {
      let zone = TimeZone(identifier: z["zone"]!.string!)!
      for l in z["langs"]!.array! {
        let lang = lang(l["lang"]!)
        let tag = "\(z["zone"]!.string!) \(l["lang"]!.string!)"
        for v in l["windowLabel"]!.array! {
          let out = UsageDisplay.windowLabel(
            CliAgent(rawValue: v["vendor"]!.string!)!, minutes: v["minutes"]!.n, scope: v["scope"]?.string, lang: lang)
          #expect(out == v["out"]!.string, "\(tag) \(v)")
        }
        for v in l["clocks"]!.array! {
          let at = v["at"]!.n
          #expect(UsageDisplay.formatReset(at, now: now, zone: zone, lang: lang) == v["reset"]!.string, "\(tag) \(v)")
          #expect(UsageDisplay.formatClock(at, now: now, zone: zone, lang: lang) == v["clock"]!.string, "\(tag) \(v)")
        }
        for v in l["vendorStatus"]!.array! {
          let account = v["account"].map { a in
            UsageAccount(
              vendor: CliAgent(rawValue: a["vendor"]!.string!)!,
              state: UsageAccountState(rawValue: a["state"]!.string!)!,
              plan: a["plan"]?.string, at: a["at"]!.n)
          }
          let status = UsageDisplay.vendorStatus(
            v["usage"].flatMap(VendorUsage.init(json:)), account: account, now: now, lang: lang)
          #expect(status.text == v["out"]!["text"]!.string, "\(tag) \(v["name"]!)")
          #expect(windows(status.windows) == v["out"]!["windows"]!, "\(tag) \(v["name"]!)")
        }
        for v in l["chips"]!.array! {
          let out = UsageDisplay.usageChipText(UsageWindow(json: v["window"]!), now: now, zone: zone, lang: lang)
          #expect(out == v["out"]!.string, "\(tag) \(v)")
        }
        for v in l["alerts"]!.array! {
          let a = v["alert"]!
          let alert = UsageAlert(
            vendor: CliAgent(rawValue: a["vendor"]!.string!)!, minutes: a["minutes"]!.n, scope: a["scope"]?.string,
            percent: a["percent"]!.n, level: UsageAlertLevel(rawValue: Int(a["level"]!.n))!,
            resetsAt: a["resetsAt"]?.number)
          let text = UsageDisplay.usageAlertText(alert, now: now, zone: zone, lang: lang)
          #expect(text.title == v["out"]!["title"]!.string, "\(tag) \(a)")
          #expect(text.body == v["out"]!["body"]!.string, "\(tag) \(a)")
        }
      }
    }
  }
}
