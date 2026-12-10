// Replays the vectors of src/main/remote's pure parts (PRD F22): remote-feed.json, remote-photos.json,
// remote-devices.json, remote-github-start.json and remote-gui-prompts.json. Compared as JSON values where the TS key
// order follows its input (an item or a question passed through with a spread) rather than the code.
import Foundation
import Testing

@testable import WaviKit

private func unordered(_ v: OrderedJSON?) -> JSONValue {
  switch v ?? .null {
  case .null: .null
  case .bool(let b): .bool(b)
  case .number(let n): .number(n)
  case .string(let s): .string(s)
  case .array(let a): .array(a.map { unordered($0) })
  case .object(let o): .object(Dictionary(uniqueKeysWithValues: o.entries.map { ($0.key, unordered($0.value)) }))
  }
}

private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

private func bytes(_ hex: String) -> Data {
  var out = Data()
  var i = hex.startIndex
  while i < hex.endIndex {
    let next = hex.index(i, offsetBy: 2)
    out.append(UInt8(hex[i..<next], radix: 16)!)
    i = next
  }
  return out
}

// MARK: - Feed

/// A chat item from the vector file (the fields forPhone looks at and keeps).
private func chatItem(_ v: OrderedJSON) -> ChatItem {
  let o = v.object!
  let id = o["id"]!.string!
  let at = o["at"]!.number!
  let strings = { (key: String) in o[key]?.array?.compactMap(\.string) }
  switch o["kind"]!.string! {
  case "user":
    return .user(
      id: id, at: at, text: o["text"]!.string!, images: Int(o["images"]!.number!), attachments: strings("attachments"))
  case "text":
    return .text(id: id, at: at, text: o["text"]!.string!, parent: o["parent"]?.string, images: strings("images"))
  case "thinking":
    return .thinking(id: id, at: at, text: o["text"]!.string!, ms: o["ms"]?.number, parent: o["parent"]?.string)
  case "tool":
    var tool = ChatTool(
      id: id, at: at, name: o["name"]!.string!, arg: o["arg"]!.string!, state: ToolState(rawValue: o["state"]!.string!)!
    )
    tool.parent = o["parent"]?.string
    tool.output = o["output"]?.string
    tool.input = o["input"]?.string
    tool.exit = o["exit"]?.number
    tool.images = strings("images")
    return .tool(tool)
  case "system": return .system(id: id, at: at, text: o["text"]!.string!)
  default: return .unknown(id: id, at: at)
  }
}

@Test(arguments: OrderedCase.list("remote-feed", "forPhone"))
private func forPhone(_ c: OrderedCase) {
  let items = (c["items"]?.array ?? []).map(chatItem)
  #expect(unordered(.array(TranscriptChat.forPhone(items).map(\.json))) == unordered(c["out"]))
}

// MARK: - Photos

@Test(arguments: OrderedCase.list("remote-photos", "sniff"))
private func sniff(_ c: OrderedCase) {
  #expect(Remote.sniffPhoto(bytes(c["hex"]!.string!))?.rawValue == c["out"]?.string)
}

@Test(arguments: OrderedCase.list("remote-photos", "base64"))
private func base64(_ c: OrderedCase) {
  #expect(hex(Remote.decodeBase64(c["text"]!.string!)) == c["hex"]?.string)
}

@Test(arguments: OrderedCase.list("remote-photos", "problems"))
private func photoProblem(_ c: OrderedCase) {
  let lang: Lang = c["lang"]?.string == "en" ? .en : .zh
  let data = Remote.decodeBase64(c["data"]!.string!)
  let problem: PhotoProblem =
    data.isEmpty || data.count > Remote.Limits.photoBytes
    ? .tooLarge : Remote.sniffPhoto(data) == nil ? .unsupported : .heic
  #expect(problem.message(lang) == c["out"]?.string)
}

// MARK: - Devices

@Test(arguments: OrderedCase.list("remote-devices", "loads") + OrderedCase.list("remote-devices", "loneSurrogates"))
private func deviceLoad(_ c: OrderedCase) {
  #expect(OrderedJSON.array(StoredDevice.parseList(c["input"]).map(\.json)).stringify() == c["out"]?.stringify())
}

// MARK: - 交给 agent

@Test(arguments: OrderedCase.list("remote-github-start", "cases"))
private func startItem(_ c: OrderedCase) {
  let detail = BoardDetail(json: unordered(c["detail"]))
  let pr = c["pr"]?.object.map { p in
    (startAt: p["startAt"]!.string!, baseRef: p["baseRef"]!.string!, headRef: p["headRef"]?.string)
  }
  let taken = Set((c["taken"]?.array ?? []).compactMap(\.string))
  for lang in [Lang.zh, .en] {
    let out = GitHubBoard.startItem(detail, pr: pr, prefix: c["prefix"]!.string!, taken: taken, lang: lang)
    #expect(out.json.stringify() == c[lang == .zh ? "zh" : "en"]?.stringify(), "\(lang)")
  }
}

// MARK: - GUI prompts

private func guiPrompt(_ v: OrderedJSON) -> GuiPrompt {
  let o = v.object!
  let id = o["id"]!.string!
  switch o["kind"]!.string! {
  case "permission":
    let options = o["options"]!.array!.map { op in
      GuiPermissionOption(
        id: op.object!["id"]!.string!, label: op.object!["label"]!.string!,
        kind: GuiPermissionOption.Kind(rawValue: op.object!["kind"]!.string!)!)
    }
    return .permission(id: id, tool: o["tool"]!.string!, detail: o["detail"]!.string!, options: options)
  case "question":
    let questions = o["questions"]!.array!.map { q in
      let q = q.object!
      return AgentQuestion(
        header: q["header"]?.string, question: q["question"]!.string!, multiSelect: q["multiSelect"]!.bool!,
        options: q["options"]!.array!.map {
          QuestionOption(label: $0.object!["label"]!.string!, description: $0.object!["description"]?.string)
        })
    }
    return .question(id: id, questions: questions)
  default:
    return .plan(id: id, plan: o["plan"]!.string!)
  }
}

private func record(_ v: OrderedJSON?) -> JSRecord<String> {
  var out = JSRecord<String>()
  for (k, value) in v?.object?.entries ?? [] { out[k] = value.string! }
  return out
}

@Test(arguments: OrderedCase.list("remote-gui-prompts", "ids"))
private func promptId(_ c: OrderedCase) {
  #expect(GuiPromptsLogic.remotePromptId(c["session"]!.string!, c["prompt"]!.string!) == c["out"]?.string)
}

@Test(arguments: OrderedCase.list("remote-gui-prompts", "toolInputs"))
private func toolInput(_ c: OrderedCase) {
  #expect(GuiPromptsLogic.toolInputOf(c["tool"]!.string!, c["arg"]!.string!).stringify() == c["out"]?.stringify())
}

@Test(arguments: OrderedCase.list("remote-gui-prompts", "prompts"))
private func guiPromptCase(_ c: OrderedCase) {
  let prompt = guiPrompt(c["prompt"]!)
  #expect(
    unordered(GuiPromptsLogic.remotePromptOf(prompt, sessionId: "s1", createdAt: 1_730_000_000_000).json)
      == unordered(c["remote"]))
  for o in c["options"]?.array ?? [] {
    let decision = PermissionDecision(rawValue: o.object!["decision"]!.string!)!
    #expect(GuiPromptsLogic.optionFor(prompt, decision) == o.object!["out"]?.string, "\(decision)")
  }
  for p in c["plans"]?.array ?? [] {
    let decision = PlanDecision(rawValue: p.object!["decision"]!.string!)!
    let answer = GuiPromptsLogic.planAnswer(prompt, decision, message: p.object!["message"]?.string)
    #expect(OrderedJSON.text(answer?.json) == OrderedJSON.text(p.object!["out"]), "\(decision)")
  }
  for a in c["answers"]?.array ?? [] {
    let answer = GuiPromptsLogic.questionAnswer(prompt, record(a.object!["answers"]))
    #expect(OrderedJSON.text(answer?.json) == OrderedJSON.text(a.object!["out"]))
  }
}

@Test func guiPromptsStore() {
  var store = GuiPrompts()
  for step in OrderedCase.list("remote-gui-prompts", "steps") {
    let op = step["op"]!.object!
    let session = op["session"]!.string!
    if op["op"]?.string == "set" {
      store.set(session, op["prompts"]!.array!.map(guiPrompt), at: op["at"]!.number!)
    } else {
      store.clear(session)
    }
    #expect(unordered(.array(store.list { _ in true }.map(\.json))) == unordered(step["all"]), "\(step.name)")
    #expect(unordered(.array(store.list { $0 != "s2" }.map(\.json))) == unordered(step["withoutS2"]), "\(step.name)")
    for g in step["get"]?.array ?? [] {
      let got = store.get(g.object!["id"]!.string!)
      let want = g.object!["out"]?.object
      #expect(got?.sessionId == want?["sessionId"]?.string, "\(step.name)")
      #expect(got.map { unordered(guiPromptJSON($0.prompt)) } == want.map { unordered($0["prompt"]) }, "\(step.name)")
    }
  }
}

/// A GuiPrompt back as the TS object (for comparing what `get` returns).
private func guiPromptJSON(_ p: GuiPrompt) -> OrderedJSON {
  switch p {
  case .permission(let id, let tool, let detail, let options):
    .fields([
      ("kind", .string("permission")), ("id", .string(id)), ("tool", .string(tool)), ("detail", .string(detail)),
      (
        "options",
        .array(
          options.map {
            .fields([("id", .string($0.id)), ("label", .string($0.label)), ("kind", .string($0.kind.rawValue))])
          })
      ),
    ])
  case .question(let id, let questions):
    .fields([("kind", .string("question")), ("id", .string(id)), ("questions", .array(questions.map(\.guiJSON)))])
  case .plan(let id, let plan):
    .fields([("kind", .string("plan")), ("id", .string(id)), ("plan", .string(plan))])
  }
}
