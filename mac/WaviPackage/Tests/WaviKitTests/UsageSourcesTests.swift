// Replays Vectors/usage-sources.json (src/main/usage-stats/sources.vectors.test.ts): each agent's log fixture read into
// its records, OpenCode's rows, and `merge` in two zones; Vectors/usage-records.json (src/shared/usage-records.ts) and
// Vectors/model-prices.json (src/shared/model-prices.ts).
import Foundation
import Testing

@testable import WaviKit

private let sources = Vectors.load("usage-sources", as: JSONValue.self)
private let records = Vectors.load("usage-records", as: JSONValue.self)
private let prices = Vectors.load("model-prices", as: JSONValue.self)

private func lines(of text: String, chunk: Int) -> [String] {
  var splitter = UsageLineSplitter()
  let bytes = Array(text.utf8)
  var out: [String] = []
  var i = 0
  while i < bytes.count {
    out += splitter.push(bytes[i..<min(i + chunk, bytes.count)])
    i += chunk
  }
  return out + splitter.finish()
}

@Suite struct UsageSourcesTests {
  static let home = sources["home"]!.string!
  static let files = VectorCase.list("usage-sources", "files") { v, _ in "\(v["agent"]!.string!) \(v["path"]!.string!)"
  }

  @Test(arguments: files) func file(_ c: VectorCase) {
    let agent = StatsAgent(rawValue: c.value["agent"]!.string!)!
    let expected = c.value["records"]!
    // Chunks of one byte, a few bytes and the whole file: a line or a CRLF split across chunks reads the same.
    for chunk in [1, 7, Int.max / 2] {
      var parser = UsageLogParser(agent: agent, path: "/fixture/" + c.value["path"]!.string!, home: Self.home)
      for line in lines(of: c.value["text"]!.string!, chunk: chunk) { parser.feed(line: line) }
      #expect(JSONValue.array(parser.finish().map(\.json)) == expected, "chunk \(chunk)")
    }
  }

  @Test func openCode() {
    var parser = UsageLogParser(agent: .opencode, path: "/fixture/opencode.db", home: Self.home)
    for row in sources["opencode"]!["rows"]!.array! {
      parser.feedOpenCode(
        session: row["session"]?.string, data: row["data"]?.string, directory: row["directory"]?.string)
    }
    #expect(JSONValue.array(parser.finish().map(\.json)) == sources["opencode"]!["records"]!)
  }

  static let merges: [VectorCase] = sources["merges"]!.array!.flatMap { z in
    z["cases"]!.array!.map { c in
      var value = c.object!
      value["zone"] = z["zone"]
      return VectorCase(name: "\(z["zone"]!.string!) · \(c["name"]!.string!)", value: .object(value))
    }
  }

  @Test(arguments: merges) func merge(_ c: VectorCase) {
    let results = c.value["results"]!.array!.map { $0.array!.map(StoredUsageRecord.init(json:)) }
    let data = UsageLogParser.merge(results, zone: TimeZone(identifier: c.value["zone"]!.string!)!)
    #expect(data.json == c.value["out"]!)
  }

  @Test func lineSplitter() {
    var splitter = UsageLineSplitter()
    #expect(splitter.push(Array("a\r".utf8)) == ["a"])
    #expect(splitter.push(Array("\nb\r\rc".utf8)) == ["b", ""])
    #expect(splitter.push([0xFF, 0x0A, 0xE4, 0xB8]) == ["c\u{FFFD}"])
    #expect(splitter.push([0xAD]) == [])
    #expect(splitter.finish() == ["中"])
    #expect(splitter.finish() == [])
  }

  @Test func claudeUsage() {
    for v in records["claudeUsage"]!.array! {
      let out = UsageRecords.claudeUsage(OrderedJSON.parse(v["line"]!.string!)!).map { u -> JSONValue in
        .fields([
          ("id", .string(u.id)), ("model", .string(u.model)), ("input", .number(u.input)),
          ("cacheWrite", .number(u.cacheWrite)), ("cacheRead", .number(u.cacheRead)), ("output", .number(u.output)),
        ])
      }
      #expect(out ?? .null == v["out"]!, "\(v["line"]!)")
    }
  }

  @Test func codexTokenCount() {
    for v in records["codexTokenCount"]!.array! {
      let out = UsageRecords.codexTokenCount(OrderedJSON.parse(v["line"]!.string!)!).map { tc -> JSONValue in
        let last = tc.last.map { l -> JSONValue in
          .fields([("input", .number(l.input)), ("cached", .number(l.cached)), ("output", .number(l.output))])
        }
        return .fields([("runningTotal", .number(tc.runningTotal)), ("last", last ?? .null)])
      }
      #expect(out ?? .null == v["out"]!, "\(v["line"]!)")
    }
  }

  @Test func entryTime() {
    for v in records["entryTime"]!.array! {
      #expect(UsageRecords.entryTime(OrderedJSON.parse(v["line"]!.string!)!, fallback: -1) == v["out"]!.n, "\(v)")
    }
  }

  @Test func modelPrices() {
    for v in prices["priceOf"]!.array! {
      let out = ModelPrices.priceOf(v["model"]!.string!).map { p -> JSONValue in
        .fields([
          ("input", .number(p.input)), ("output", .number(p.output)), ("cacheRead", p.cacheRead.map(JSONValue.number)),
          ("cacheWrite", p.cacheWrite.map(JSONValue.number)),
        ])
      }
      #expect(out ?? .null == v["out"]!, "\(v["model"]!)")
    }
    for v in prices["apiCost"]!.array! {
      let cost = ModelPrices.apiCost(v["model"]!.string!, TokenSplit(json: v["split"]!))
      #expect(cost.map(JSONValue.number) ?? .null == v["out"]!, "\(v)")
    }
  }
}
