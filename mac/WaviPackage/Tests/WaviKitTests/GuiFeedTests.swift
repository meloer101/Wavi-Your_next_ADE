// Replays Vectors/gui-feed.json (src/renderer/gui/gui-feed.vectors.test.ts): the GUI chat's feed blocks with their
// subagent subtrees, an edited message's versions, the run row and clocks, folding, the send flight, the `/` menu, the
// model menu's families and the image preview's view math.
import Testing

@testable import WaviKit

private let feed = Vectors.load("gui-feed", as: JSONValue.self)

private func items(_ value: JSONValue?) -> [ChatItem] { (value?.array ?? []).compactMap(ChatItem.init(vector:)) }

private func point(_ value: JSONValue?) -> GuiPoint {
  GuiPoint(x: value?["x"]?.number ?? 0, y: value?["y"]?.number ?? 0)
}

private func size(_ value: JSONValue?) -> ImageZoom.Size {
  ImageZoom.Size(w: value?["w"]?.number ?? 0, h: value?["h"]?.number ?? 0)
}

private func command(_ value: JSONValue) -> GuiCommand {
  GuiCommand(
    name: value["name"]?.string ?? "", description: value["description"]?.string ?? "",
    argumentHint: value["argumentHint"]?.string, kind: value["kind"]?.string.flatMap(GuiCommand.Kind.init(rawValue:)))
}

@Test func feedSubtreesMatchTheTS() {
  for vector in feed["feeds"]?.array ?? [] {
    let list = items(vector["items"])
    let (top, children) = GuiFeed.split(list)
    var expected: [String] = []
    for block in vector["blocks"]?.array ?? [] {
      if block["kind"]?.string == "steps" {
        expected.append("steps " + (block["items"]?.strings ?? []).joined(separator: ","))
        for pair in block["nested"]?.array ?? [] {
          let id = pair.array?.first?.string ?? ""
          #expect(children[id]?.map(\.id) == pair.array?.last?.strings, "\(id)")
        }
      } else {
        expected.append("item " + (block["key"]?.string ?? ""))
      }
    }
    // The top level grouped as the transcript draws it (feedBlocks): runs of tool calls and thinking become one steps
    // block, an unknown line is skipped without ending a run; the order and the grouping match the TS.
    var blocks: [String] = []
    var run: [String]?
    func close() {
      if let run { blocks.append("steps " + run.joined(separator: ",")) }
      run = nil
    }
    for item in top {
      switch item {
      case .unknown: continue
      case .tool, .thinking: run = (run ?? []) + [item.id]
      default:
        close()
        blocks.append("item \(item.id)")
      }
    }
    close()
    #expect(blocks == expected)
  }
}

@Test func branchedChatMatchesTheTS() {
  let vector = feed["branches"]
  let list = items(vector?["items"])
  let branches = (vector?["branches"]?.array ?? []).map { b in
    GuiBranch(messageId: b["messageId"]?.string ?? "", older: (b["older"]?.array ?? []).map(items))
  }
  for c in vector?["cases"]?.array ?? [] {
    var viewing: [String: Int] = [:]
    // A Map built from pairs keeps the last value per key.
    for pair in c["viewing"]?.array ?? [] { viewing[pair.array?.first?.string ?? ""] = pair.array?.last?.int ?? 0 }
    let out = GuiFeed.branchedChat(list, branches: branches, viewing: viewing)
    #expect(out.items.map(\.id) == c["items"]?.strings, "\(c["viewing"] ?? .null)")
    #expect(out.readOnlyFrom == c["readOnlyFrom"]?.int)
    var switches: [String: BranchSwitch] = [:]
    for pair in c["switches"]?.array ?? [] {
      let s = pair.array?.last
      switches[pair.array?.first?.string ?? ""] = BranchSwitch(
        messageId: s?["messageId"]?.string ?? "", index: s?["index"]?.int ?? 0, count: s?["count"]?.int ?? 0)
    }
    #expect(out.switches == switches)
  }
}

@Test func runRowsAndClocksMatchTheTS() {
  for vector in feed["runs"]?.array ?? [] {
    let live = vector["live"].flatMap { l -> GuiLive? in
      guard let kind = l["kind"]?.string.flatMap(GuiLive.Kind.init(rawValue:)) else { return nil }
      return GuiLive(kind: kind, text: l["text"]?.string ?? "")
    }
    let row = GuiFeed.runRow(
      items: items(vector["items"]), live: live, busy: vector["busy"]?.bool == true,
      busySince: vector["busySince"]?.number, waiting: !(vector["prompts"]?.array ?? []).isEmpty)
    let out = vector["out"]
    if out == .null || out == nil {
      #expect(row == nil)
    } else {
      #expect(row?.tool?.id == out?["tool"]?.string)
      #expect(row?.since == out?["since"]?.number)
    }
  }
  for vector in feed["clocks"]?.array ?? [] {
    let ms = vector["ms"]?.number ?? 0
    #expect(GuiFeed.runClock(ms) == vector["run"]?.string, "\(ms)")
  }
}

@Test func foldsAndFlightsMatchTheTS() {
  for vector in feed["folds"]?.array ?? [] {
    let out = GuiFeed.foldsMessage(
      height: vector["height"]?.number ?? 0, line: vector["line"]?.number ?? 0, rows: vector["rows"]?.int ?? 0)
    #expect(out == vector["out"]?.bool)
  }
  for vector in feed["flights"]?.array ?? [] {
    let out = GuiFeed.flight(
      from: point(vector["from"]), to: point(vector["to"]), height: vector["height"]?.number ?? 0,
      line: vector["line"]?.number ?? 0, reduced: vector["reduced"]?.bool == true)
    let want = vector["out"]
    switch out {
    case .fade: #expect(want?["kind"]?.string == "fade")
    case .fly(let dx, let dy):
      #expect(want?["kind"]?.string == "fly")
      #expect(dx == want?["dx"]?.number && dy == want?["dy"]?.number)
    }
  }
}

@Test func slashMenuMatchesTheTS() {
  for vector in feed["slash"]?.array ?? [] {
    #expect(GuiFeed.slashQuery(vector["draft"]?.string ?? "") == vector["out"]?.string, "\(vector["draft"] ?? .null)")
  }
  for vector in feed["groups"]?.array ?? [] {
    let groups = GuiFeed.slashGroups((vector["commands"]?.array ?? []).map(command))
    let want = vector["out"]?.array ?? []
    #expect(groups.count == want.count)
    for (group, w) in zip(groups, want) {
      #expect(group.skills == w["skills"]?.bool)
      #expect(group.commands.map(\.name) == w["names"]?.strings)
      #expect(group.start == w["start"]?.int)
    }
  }
  for vector in feed["steps"]?.array ?? [] {
    let out = GuiFeed.stepIndex(vector["index"]?.int ?? 0, vector["delta"]?.int ?? 0, vector["length"]?.int ?? 0)
    #expect(out == vector["out"]?.int)
  }
}

@Test func modelFamiliesMatchTheTS() {
  for vector in feed["families"]?.array ?? [] {
    let values = (vector["values"]?.array ?? []).map { ($0["value"]?.string ?? "", $0["label"]?.string ?? "") }
    let families = GuiFeed.modelFamilies(values.map { (value: $0.0, label: $0.1) })
    let want = vector["out"]?.array ?? []
    #expect(families.count == want.count)
    for (family, w) in zip(families, want) {
      #expect(family.key == w["key"]?.string)
      #expect(family.name == w["name"]?.string)
      #expect(family.versions.map(\.value) == (w["versions"]?.array ?? []).compactMap { $0["value"]?.string })
      #expect(
        family.versions.map(\.version)
          == (w["versions"]?.array ?? []).map { ($0["version"]?.array ?? []).compactMap(\.int) })
    }
  }
}

@Test func modelTilesShowThePickOrTheNewest() {
  let families = GuiFeed.modelFamilies([
    (value: "default", label: "默认"), (value: "opus-4-7", label: "Opus 4.7"), (value: "opus-5-5", label: "Opus 5.5"),
    (value: "sonnet-5", label: "Sonnet 5"), (value: "sonnet-5-5", label: "Sonnet 5.5"),
  ])
  let tiles = GuiFeed.modelTiles(families, picked: "opus-4-7")
  #expect(tiles.map(\.family.name) == ["默认", "Opus", "Sonnet"])
  #expect(tiles.map(\.shown.value) == ["default", "opus-4-7", "sonnet-5-5"])
  #expect(tiles.map(\.picked) == [false, true, false])
  #expect(tiles.map { GuiFeed.modelNumber($0.shown) } == ["默认", "4.7", "5.5"])
  #expect(GuiFeed.modelTiles(families, picked: nil).allSatisfy { !$0.picked })
  // The search matches a family's name or any of its models' labels, case and outer spaces aside.
  #expect(GuiFeed.modelTiles(families, picked: nil, query: " SON ").map(\.family.name) == ["Sonnet"])
  #expect(GuiFeed.modelTiles(families, picked: nil, query: "4.7").map(\.family.name) == ["Opus"])
  #expect(GuiFeed.modelTiles(families, picked: nil, query: "gpt").isEmpty)
}

@Test func zoomMatchesTheTS() {
  for vector in feed["zoom"]?.array ?? [] {
    let image = size(vector["image"])
    let stage = size(vector["stage"])
    let fit = ImageZoom.fitScale(image, stage)
    #expect(fit == vector["fit"]?.number)
    #expect([0.01, 0.5, 20].map(ImageZoom.clampScale) == (vector["clamped"]?.array ?? []).compactMap(\.number))
    #expect(
      ImageZoom.zoomOffset(GuiPoint(x: 10, y: -20), from: 1, to: 2, at: GuiPoint(x: 100, y: 50))
        == point(vector["offset"]))
    #expect(ImageZoom.clampOffset(GuiPoint(x: 5000, y: -5000), image, 2, stage) == point(vector["limit"]))
    #expect(
      [ImageZoom.canPan(image, fit, stage), ImageZoom.canPan(image, 2, stage)]
        == (vector["pan"]?.array ?? []).compactMap(\.bool))
    #expect([ImageZoom.ratioLabel(fit), ImageZoom.ratioLabel(1.255)] == vector["ratio"]?.strings)
  }
}

@Test func markdownPicturesMatchTheTS() {
  let texts = feed["markdownImages"]?.array ?? []
  #expect(!texts.isEmpty)
  for vector in texts {
    let text = vector["text"]?.string ?? ""
    #expect(GuiFeed.markdownImageSources(text) == vector["sources"]?.strings, "\(text)")
  }
  let paths = feed["imagePaths"]?.array ?? []
  #expect(!paths.isEmpty)
  for vector in paths {
    let src = vector["src"]?.string ?? ""
    #expect(GuiFeed.markdownImagePath(src, cwd: "/Users/m/proj/") == vector["inFolder"]?.string, "\(src)")
    #expect(GuiFeed.markdownImagePath(src, cwd: nil) == vector["noFolder"]?.string, "\(src)")
  }
}
