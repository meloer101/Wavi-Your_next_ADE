// Replays Vectors/usage-labels.json (src/renderer/settings/usage/labels.vectors.test.ts): 设置 · 额度's bar labels and
// KPIs in two zones and both languages, the chart's top, axis ticks and share text; and the heatmap's facts.
import Foundation
import Testing

@testable import WaviKit

private let file = Vectors.load("usage-labels", as: JSONValue.self)

@Suite struct UsageLabelsTests {
  @Test func barLabelsAndKpisMatchTheTS() {
    for z in file["zones"]!.array! {
      let zone = TimeZone(identifier: z["zone"]!.string!)!
      for c in z["cases"]!.array! {
        let data = UsageDataset(json: c["data"]!)
        for period in StatsPeriod.allCases {
          let view = UsageStats.usageView(data, period: period, now: c["now"]!.n, zone: zone)
          for (lang, key) in [(Lang.zh, "zh"), (Lang.en, "en")] {
            let want = c["periods"]![period.rawValue]![key]!
            let bars = view.bars.indices.map { UsageLabels.barLabel(view, $0, zone: zone, lang: lang) }
            let name = "\(z["zone"]!.string!) · \(c["name"]!.string!) · \(period) · \(key)"
            #expect(bars == want["bars"]!.array!.map { $0.string! }, "\(name)")
            let kpis = UsageLabels.kpis(view, zone: zone, lang: lang)
            let wantKpis = want["kpis"]!.array!.map {
              UsageKpi(
                label: $0["label"]!.string!, num: $0["num"]!.string!, unit: $0["unit"]!.string!,
                sub: $0["sub"]!.string!, change: $0["change"] == .bool(true))
            }
            #expect(kpis == wantKpis, "\(name)")
          }
        }
      }
    }
  }

  @Test func chartTopAxisAndSharesMatchTheTS() {
    for v in file["niceMax"]!.array! { #expect(UsageLabels.niceMax(v["n"]!.n) == v["out"]!.n, "\(v["n"]!.n)") }
    for (lang, key) in [(Lang.zh, "zh"), (Lang.en, "en")] {
      for v in file["axis"]![key]!.array! {
        #expect(UsageLabels.axisLabel(v["n"]!.n, max: v["max"]!.n, lang: lang) == v["out"]!.string!, "\(v)")
      }
    }
    for v in file["share"]!.array! { #expect(UsageLabels.shareText(v["s"]!.n) == v["out"]!.string!, "\(v)") }
  }

  @Test func heatmapFacts() {
    let zone = TimeZone(identifier: "Asia/Shanghai")!
    let day = Date(timeIntervalSince1970: 1_792_540_800).timeIntervalSince1970 * 1000  // 2026-10-21 00:00 +08
    let heat = Heatmap(days: [], longestStreak: 41, busiest: HeatDay(day: day, tokens: 3_100_000, level: 4))
    #expect(UsageLabels.heatFacts(heat, zone: zone, lang: .zh) == ["最长连续 41 天", "最忙 10 月 21 日 · 310 万"])
    #expect(
      UsageLabels.heatFacts(heat, zone: zone, lang: .en) == ["Longest streak 41 days", "Busiest Oct 21 · 3.10 M"])
    let one = Heatmap(days: [], longestStreak: 1, busiest: nil)
    #expect(UsageLabels.heatFacts(one, zone: zone, lang: .en) == ["Longest streak 1 day"])
    #expect(UsageLabels.heatFacts(Heatmap(days: [], longestStreak: 0, busiest: nil), zone: zone, lang: .zh).isEmpty)
  }
}
