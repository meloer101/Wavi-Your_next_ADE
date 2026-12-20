// Replays Vectors/browser-agent.json (src/main/browser/browser-agent.vectors.test.ts): the snapshot outline, key parsing,
// the console / network listings, the console summary and what 「发给 agent」 types, the page chords, page-text cleaning,
// 标注's selector, label, source, geometry and text, and the console row, as the TS computes them.
import Foundation
import Testing

@testable import WaviKit

private let v = Vectors.load("browser-agent", as: JSONValue.self)

private func list(_ name: String, in value: JSONValue? = v) -> [JSONValue] { value?[name]?.array ?? [] }
private func num(_ value: JSONValue?) -> Double { value?.number ?? .nan }
private func int(_ value: JSONValue?) -> Int { Int(value?.number ?? -1) }
private func str(_ value: JSONValue?) -> String? { value?.string }

private func level(_ raw: String?) -> BrowserAgent.Level { BrowserAgent.Level(rawValue: raw ?? "") ?? .info }

private func box(_ v: JSONValue?) -> BrowserAnnotate.Box {
  BrowserAnnotate.Box(x: num(v?["x"]), y: num(v?["y"]), width: num(v?["width"]), height: num(v?["height"]))
}

private func entry(_ v: JSONValue) -> BrowserAgent.ConsoleEntry {
  BrowserAgent.ConsoleEntry(
    level: level(str(v["level"])), message: str(v["message"]) ?? "", source: str(v["source"]) ?? "",
    line: int(v["line"]))
}

private func summary(_ v: JSONValue?) -> BrowserAgent.ConsoleSummary {
  BrowserAgent.ConsoleSummary(
    errors: int(v?["errors"]), warnings: int(v?["warnings"]), recentErrors: list("recentErrors", in: v).map(entry))
}

private func element(_ v: JSONValue?) -> BrowserAnnotate.Element? {
  guard let v, v != .null else { return nil }
  return BrowserAnnotate.Element(
    selector: str(v["selector"]) ?? "", label: str(v["label"]) ?? "", box: box(v["box"]), text: str(v["text"]) ?? "",
    component: str(v["component"]), source: str(v["source"]))
}

@Suite struct BrowserAgentTests {
  @Test func theSnapshotOutlineMatchesTheTS() {
    #expect(str(v["pageNote"]) == BrowserAgent.pageNote)
    let cases = list("renderAxTree")
    #expect(cases.count == 7)
    for (i, item) in cases.enumerated() {
      let nodes = list("nodes", in: item).compactMap(BrowserAgent.AxNode.init(json:))
      let tree = BrowserAgent.renderAxTree(nodes)
      #expect(tree.text == str(item["text"]), "tree \(i)")
      #expect(tree.count == int(item["count"]), "count \(i)")
      let refs = list("refs", in: item).map { "\(str($0.array?[0]) ?? "")=\(int($0.array?[1]))" }
      #expect(tree.refs.map { "\($0.ref)=\($0.node)" } == refs, "refs \(i)")
    }
  }

  @Test func keysParseAsTheTSParsesThem() {
    let cases = list("parseKeyPress")
    #expect(cases.count == 40)
    for item in cases {
      let input = str(item["input"]) ?? ""
      let out = item["out"]
      let press = BrowserAgent.parseKeyPress(input)
      guard let out, out != .null else {
        #expect(press == nil, "\(input)")
        continue
      }
      #expect(press?.modifiers == int(out["modifiers"]), "modifiers \(input)")
      #expect(press?.key == str(out["key"]), "key \(input)")
      #expect(press?.code == str(out["code"]), "code \(input)")
      #expect(press?.vk == int(out["vk"]), "vk \(input)")
      #expect(press?.text == str(out["text"]), "text \(input)")
      #expect(press?.commands == out["commands"]?.array?.compactMap(\.string), "commands \(input)")
    }
  }

  @Test func listingsMatchTheTS() {
    for item in list("capText") {
      #expect(BrowserAgent.capText(str(item["text"]) ?? "", max: int(item["max"])) == str(item["out"]))
    }
    let consoles = list("formatConsole")
    #expect(consoles.count == 4)
    for item in consoles {
      let entries = list("entries", in: item).map {
        BrowserAgent.ConsoleLine(
          level: level(str($0["level"])), text: str($0["text"]) ?? "", location: str($0["where"]) ?? "")
      }
      #expect(BrowserAgent.formatConsole(entries, limit: int(item["limit"])) == str(item["out"]))
    }
    let networks = list("formatNetwork")
    #expect(networks.count == 4)
    for item in networks {
      let requests = list("requests", in: item).map {
        BrowserAgent.RequestLine(
          method: str($0["method"]) ?? "", url: str($0["url"]) ?? "", status: $0["status"]?.number.map { Int($0) },
          failed: str($0["failed"]), type: str($0["type"]) ?? "")
      }
      #expect(BrowserAgent.formatNetwork(requests, limit: int(item["limit"])) == str(item["out"]))
    }
  }

  @Test func theConsoleSummaryAndItsTextMatchTheTS() {
    var running = BrowserAgent.ConsoleSummary()
    let adds = list("addConsoleEntry")
    #expect(adds.count == 17)
    for item in adds {
      running = BrowserAgent.addConsoleEntry(running, entry(item["entry"] ?? .null))
      #expect(running == summary(item["out"]))
    }
    for (key, lang) in [("zh", Lang.zh), ("en", Lang.en)] {
      let cases = list("formatErrorsForAgent", in: v[key])
      #expect(cases.count == 9)
      for item in cases {
        let s = summary(item["summary"])
        let url = str(item["pageUrl"]) ?? ""
        #expect(BrowserAgent.formatErrorsForAgent(s, pageUrl: url, lang: lang) == str(item["out"]), "\(key) \(url)")
        #expect(BrowserAgent.formatErrorsForAgent(s, pageUrl: url, limit: 5, lang: lang) == str(item["limit5"]))
      }
      for item in list("consoleLine", in: v[key]) {
        let line = BrowserAgent.consoleLine(
          summary(item["summary"]), loading: item["loading"] == .bool(true), lang: lang)
        #expect(line.errors == str(item["out"]?["errors"]), "\(key) errors")
        #expect(line.rest == str(item["out"]?["rest"]), "\(key) rest")
      }
    }
  }

  @Test func chordsAndPageTextMatchTheTS() {
    let chords = list("pageChord")
    #expect(chords.count == 23)
    for item in chords {
      let input = item["input"]
      let key = BrowserAgent.PageKey(
        code: str(input?["code"]) ?? "", meta: input?["meta"] == .bool(true), shift: input?["shift"] == .bool(true),
        alt: input?["alt"] == .bool(true), control: input?["control"] == .bool(true))
      let type = str(input?["type"]) ?? ""
      // Key-down only: the app asks on key down, so the key type is checked here as the TS does it.
      let out = type == "keyDown" || type == "rawKeyDown" ? BrowserAgent.pageChord(key) : nil
      let expected: BrowserAgent.ChordTarget? =
        switch str(item["out"]?["kind"]) {
        case "app": .app(str(item["out"]?["command"]) ?? "")
        case "page": BrowserAgent.PageAction(rawValue: str(item["out"]?["action"]) ?? "").map { .page($0) }
        default: nil
        }
      #expect(out == expected, "\(type) \(str(input?["code"]) ?? "")")
    }
    for item in list("cleanPageText") {
      #expect(BrowserAgent.cleanPageText(str(item["value"]), int(item["max"])) == str(item["out"]))
    }
  }

  @Test func annotateElementsMatchTheTS() {
    let selectors = list("selectors")
    #expect(selectors.count == 8)
    for item in selectors {
      let chain = list("chain", in: item).map {
        BrowserAnnotate.Level(
          tag: str($0["tag"]) ?? "", id: str($0["id"]) ?? "", classes: list("classes", in: $0).compactMap(\.string),
          nth: int($0["nth"]), same: int($0["same"]))
      }
      #expect(BrowserAnnotate.buildSelector(chain) == str(item["selector"]))
      #expect(BrowserAnnotate.buildLabel(chain[0]) == str(item["label"]))
    }
    for item in list("sourceOf") {
      let out = BrowserAnnotate.sourceOf(
        file: str(item["file"]) ?? "", line: num(item["line"]), worktree: str(item["worktree"]) ?? "")
      #expect(out == str(item["out"]))
    }
  }

  @Test func annotateGeometryMatchesTheTS() {
    for item in list("circled") { #expect(BrowserAnnotate.circled(int(item["n"])) == str(item["out"])) }
    let page = (width: 375.0, height: 760.0)
    for item in list("boxes") {
      let b = box(item["box"])
      let dot = BrowserAnnotate.dotPosition(b)
      #expect(dot.left == num(item["dot"]?["left"]) && dot.top == num(item["dot"]?["top"]))
      let label = BrowserAnnotate.labelPlacement(b)
      #expect(label.top == num(item["label"]?["top"]) && label.left == num(item["label"]?["left"]))
      let el = BrowserAnnotate.Element(
        selector: "", label: "button.choose-plan", box: b, text: "", component: nil, source: nil)
      #expect(BrowserAnnotate.elementLabel(el) == str(item["elementLabel"]))
      let pop = BrowserAnnotate.popoverPlacement(b, page: page, size: (248, 86))
      #expect(pop.left == num(item["popover"]?["left"]))
      #expect(pop.top == item["popover"]?["top"]?.number)
      #expect(pop.bottom == item["popover"]?["bottom"]?.number)
    }
    for item in list("regionBox") {
      let a = (num(item["a"]?["x"]), num(item["a"]?["y"]))
      let b = (num(item["b"]?["x"]), num(item["b"]?["y"]))
      let out = BrowserAnnotate.regionBox(a, b, page: page)
      #expect(out == (item["out"] == .null ? nil : box(item["out"])))
    }
    for item in list("pagePoint") {
      let client = (num(item["client"]?["x"]), num(item["client"]?["y"]))
      let canvas = (num(item["canvas"]?["left"]), num(item["canvas"]?["top"]))
      let out = BrowserAnnotate.pagePoint(client: client, canvas: canvas, page: page)
      #expect(out?.x == item["out"]?["x"]?.number)
      #expect(out?.y == item["out"]?["y"]?.number)
    }
  }

  @Test func annotationTextMatchesTheTS() {
    for (key, lang) in [("zh", Lang.zh), ("en", Lang.en)] {
      let cases = list("formatAnnotations", in: v[key])
      #expect(cases.count == 6)
      for (i, item) in cases.enumerated() {
        let input = item["input"]
        let items = list("items", in: input).map {
          BrowserAnnotate.Annotation(
            id: int($0["id"]), kind: BrowserAnnotate.Kind(rawValue: str($0["kind"]) ?? "") ?? .region,
            box: box($0["box"]), note: str($0["note"]) ?? "", element: element($0["element"]))
        }
        let out = BrowserAnnotate.formatAnnotations(
          url: str(input?["url"]) ?? "", path: str(input?["path"]) ?? "", items: items, lang: lang)
        #expect(out == str(item["out"]), "\(key) #\(i)")
      }
    }
  }
}

// PRD v1.364: the native app's own rules, with no TS counterpart.
@Suite struct BrowserAgentNativeCommandTests {
  @Test func worktreeRelativePaths() {
    let root = "/Users/me/repo"
    #expect(BrowserAgent.worktreeRelative("a/b.png", worktree: root) == "a/b.png")
    #expect(BrowserAgent.worktreeRelative("./a//b.png", worktree: root) == "a/b.png")
    #expect(BrowserAgent.worktreeRelative("/Users/me/repo/a.png", worktree: root) == "a.png")
    #expect(BrowserAgent.worktreeRelative("/Users/me/repo/a.png", worktree: root + "/") == "a.png")
    #expect(BrowserAgent.worktreeRelative("a/../b.png", worktree: root) == "b.png")
    #expect(BrowserAgent.worktreeRelative("../other/b.png", worktree: root) == nil)
    #expect(BrowserAgent.worktreeRelative("/Users/me/repo2/a.png", worktree: root) == nil)
    #expect(BrowserAgent.worktreeRelative("/etc/passwd", worktree: root) == nil)
    #expect(BrowserAgent.worktreeRelative(".", worktree: root) == nil)
  }

  @Test func optionMatchesTextOrValue() {
    let texts = [" Light ", "Dark", "System"]
    let values = ["l", "d", "s"]
    #expect(BrowserAgent.optionIndex("Light", texts: texts, values: values) == 0)
    #expect(BrowserAgent.optionIndex("d", texts: texts, values: values) == 1)
    #expect(BrowserAgent.optionIndex("dark", texts: texts, values: values) == nil)
  }

  @Test func noOptionListsTwentyMarked() {
    let texts = (1...23).map { "Option \($0)" }
    let text = BrowserAgent.noOption("x", texts: texts)
    #expect(text.hasPrefix(BrowserAgent.pageNote))
    #expect(text.contains("\"Option 20\""))
    #expect(!text.contains("\"Option 21\""))
    #expect(text.hasSuffix("… 3 more"))
  }

  @Test func dialogTextIsMarkedAndCleaned() {
    let text = BrowserAgent.dialogOpen(.prompt, "Your name?\u{1b}[31m")
    #expect(text.hasPrefix(BrowserAgent.pageNote))
    #expect(text.contains("The page opened a prompt: \"Your name? [31m\""))
    #expect(text.contains("dialog accept [\"<text>\"]"))
    #expect(BrowserAgent.dialogOpen(.alert, "Hi").contains("The page opened an alert: \"Hi\""))
    #expect(!BrowserAgent.dialogOpen(.alert, "Hi").contains("<text>"))
  }

  @Test func waitedForWords() {
    #expect(BrowserAgent.waitedFor(.text, "Saved") == "\"Saved\" is on the page")
    #expect(BrowserAgent.waitedFor(.gone, "Loading") == "\"Loading\" is gone from the page")
    #expect(BrowserAgent.waitedFor(.url, "/done") == "the address contains \"/done\"")
  }
}

// PRD v1.366: ⇧ puts several elements in one annotation.
@Suite struct BrowserAnnotateGroupTests {
  private func element(_ selector: String, _ text: String, y: Double) -> BrowserAnnotate.Element {
    BrowserAnnotate.Element(
      selector: selector, label: "input", box: BrowserAnnotate.Box(x: 38, y: y, width: 220, height: 24), text: text,
      component: nil, source: nil)
  }

  @Test func addingKeepsOneNumberAndRefusesRepeats() {
    let first = element("#email", "", y: 321)
    var a = BrowserAnnotate.Annotation(id: 1, kind: .element, box: first.box, note: "", element: first)
    guard let two = a.adding(element("#password", "", y: 357)) else {
      Issue.record("not added")
      return
    }
    a = two
    #expect(a.boxes.count == 2)
    #expect(a.adding(element("#password", "", y: 357)) == nil)
    #expect(a.outline == BrowserAnnotate.Box(x: 38, y: 321, width: 220, height: 60 + 20))
    let region = BrowserAnnotate.Annotation(
      id: 2, kind: .region, box: BrowserAnnotate.Box(x: 0, y: 0, width: 10, height: 10), note: "", element: nil)
    #expect(region.adding(first) == nil)
    var full = BrowserAnnotate.Annotation(id: 3, kind: .element, box: first.box, note: "", element: first)
    for i in 1..<BrowserAnnotate.maxElements { full = full.adding(element("#f\(i)", "", y: Double(i))) ?? full }
    #expect(full.boxes.count == BrowserAnnotate.maxElements)
    #expect(full.adding(element("#more", "", y: 999)) == nil)
  }

  @Test func containsTakesTheEdges() {
    let box = BrowserAnnotate.Box(x: 10, y: 20, width: 30, height: 40)
    #expect(BrowserAnnotate.contains(box, 10, 20) && BrowserAnnotate.contains(box, 40, 60))
    #expect(!BrowserAnnotate.contains(box, 41, 30) && !BrowserAnnotate.contains(box, 20, 19))
  }

  @Test func textListsTheAddedElementsUnderTheNumber() {
    let first = element("#email", "you@acme.dev", y: 321)
    let a = BrowserAnnotate.Annotation(
      id: 1, kind: .element, box: first.box, note: "两个输入框的圆角改成 8", element: first,
      others: [element("#password", "", y: 357)])
    let text = BrowserAnnotate.formatAnnotations(
      url: "http://localhost:5173/", path: "/tmp/a.png", items: [a], lang: .zh)
    #expect(text.contains("① #email「you@acme.dev」220×24\n   + #password 220×24\n   说明：两个输入框的圆角改成 8"))
  }
}
