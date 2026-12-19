// Replays Vectors/shortcut-list.json (src/renderer/settings/shortcut-list.vectors.test.ts): 设置 · 快捷键's groups, rows
// and keys, each key as drawn, and formatAccelerator. The native browser has no port row (PRD v1.359): the TS's
// `port-outside` row is not the app's.
import Testing

@testable import WaviKit

@Suite struct ShortcutListTests {
  static let file = "shortcut-list"
  static var vectors: JSONValue { Vectors.load(file, as: JSONValue.self) }

  @Test func groups() {
    let words = Self.vectors["words"]!.array!.map { ($0["click"]!.string!, $0["space"]!.string!) }
    let expected = Self.vectors["groups"]!.array!
    #expect(ShortcutList.groups.map(\.id) == expected.map { $0["id"]!.string! })
    for (group, want) in zip(ShortcutList.groups, expected) {
      let rows = want["rows"]!.array!.filter { $0["id"]?.string != "port-outside" }
      #expect(group.rows.map(\.id) == rows.map { $0["id"]!.string! })
      for (row, wantRow) in zip(group.rows, rows) {
        #expect(row.keys == wantRow["keys"]!.strings!, "\(row.id)")
        #expect(row.range == wantRow["range"]!.bool!, "\(row.id)")
        let drawn = words.map { click, space in row.keys.map { ShortcutList.keyText($0, click: click, space: space) } }
        #expect(drawn == wantRow["drawn"]!.array!.map { $0.strings! }, "\(row.id)")
      }
    }
  }

  @Test(arguments: VectorCase.list(file, "accelerators") { v, _ in v["accelerator"]?.string ?? "" })
  func accelerator(_ c: VectorCase) {
    #expect(ShortcutList.accelerator(c.value["accelerator"]!.string!) == c.value["out"]!.string!)
  }
}
