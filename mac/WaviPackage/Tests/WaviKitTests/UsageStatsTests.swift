// Replays Vectors/usage-stats.json (src/shared/usage-stats.vectors.test.ts): the 额度 page's views and heatmap in two
// zones, and the number formats in both languages.
import Foundation
import Testing

@testable import WaviKit

private let file = Vectors.load("usage-stats", as: JSONValue.self)

private func zone(_ name: String) -> TimeZone { TimeZone(identifier: name)! }

@Suite struct UsageStatsTests {
  static let cases: [VectorCase] = file["zones"]!.array!.flatMap { z in
    z["cases"]!.array!.map { c in
      var value = c.object!
      value["zone"] = z["zone"]
      return VectorCase(name: "\(z["zone"]!.string!) · \(c["name"]!.string!)", value: .object(value))
    }
  }

  @Test(arguments: cases) func views(_ c: VectorCase) {
    let data = UsageDataset(json: c.value["data"]!)
    let tz = zone(c.value["zone"]!.string!)
    for period in StatsPeriod.allCases {
      let view = UsageStats.usageView(data, period: period, now: c.value["now"]!.n, zone: tz)
      #expect(view.json == c.value["views"]![period.rawValue]!, "\(period)")
    }
  }

  @Test(arguments: cases) func heatmap(_ c: VectorCase) {
    let data = UsageDataset(json: c.value["data"]!)
    let map = UsageStats.heatmap(data, now: c.value["now"]!.n, zone: zone(c.value["zone"]!.string!))
    #expect(map.compactJSON == c.value["heatmap"]!)
  }

  @Test func startOfDay() {
    for z in file["zones"]!.array! {
      for v in z["startOfDay"]!.array! {
        #expect(UsageStats.startOfDay(v["t"]!.n, zone: zone(z["zone"]!.string!)) == v["out"]!.n, "\(v)")
      }
    }
  }

  @Test func foldRows() {
    for v in file["foldRows"]!.array! {
      let rows = v["rows"]!.array!.map(ShareRow.init(json:))
      let out = UsageStats.foldRows(rows, keep: Int(v["keep"]!.n))
      #expect(JSONValue.array(out.map(\.json)) == v["out"]!)
    }
  }

  @Test func tokenParts() {
    for v in file["tokenParts"]!.array! {
      for (lang, key) in [(Lang.zh, "zh"), (.en, "en")] {
        let parts = UsageStats.tokenParts(v["n"]!.n, lang: lang)
        #expect(parts.num == v[key]!["parts"]!["num"]!.string, "\(v["n"]!) \(key)")
        #expect(parts.unit == v[key]!["parts"]!["unit"]!.string, "\(v["n"]!) \(key)")
        #expect(UsageStats.formatTokens(v["n"]!.n, lang: lang) == v[key]!["text"]!.string, "\(v["n"]!) \(key)")
      }
    }
  }

  @Test func formatUsdAndChange() {
    for v in file["formatUsd"]!.array! { #expect(UsageStats.formatUsd(v["n"]!.n) == v["out"]!.string) }
    for v in file["changeText"]!.array! {
      #expect(UsageStats.changeText(v["now"]!.n, before: v["before"]?.number) == v["out"]?.string, "\(v)")
    }
  }

  @Test func projectOf() {
    for v in file["projectOf"]!.array! {
      #expect(UsageStats.projectOf(v["cwd"]!.string!, home: v["home"]!.string!) == v["out"]!.string, "\(v)")
    }
  }

  /// toFixed rounds the exact binary value half up; printf would give 1.12 for 1.125.
  @Test func toFixedRoundsTiesUp() {
    #expect(UsageStats.toFixed(1.125, 2) == "1.13")
    #expect(UsageStats.toFixed(0.5, 0) == "1")
    #expect(UsageStats.toFixed(2.5, 0) == "3")
    #expect(UsageStats.toFixed(1.005, 2) == "1.00")
    #expect(UsageStats.toFixed(9.995, 2) == "9.99")
    #expect(UsageStats.toFixed(99.999, 2) == "100.00")
  }
}
