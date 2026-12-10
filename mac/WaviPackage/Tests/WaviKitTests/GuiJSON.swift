// Reading the GUI vectors (transcript-chat.json, gui-chat.json, gui-status.json, gui-validate.json, gui-agents.json):
// Swift values are compared through their TS JSON shape (`json`, key order ignored), and the GUI events and items the
// vectors hold are read back into Swift values.
import Testing

@testable import WaviKit

extension OrderedJSON {
  /// The value with its key order dropped, to compare with a vector read by JSONDecoder.
  var unordered: JSONValue {
    switch self {
    case .null: .null
    case .bool(let b): .bool(b)
    case .number(let n): .number(n)
    case .string(let s): .string(s)
    case .array(let a): .array(a.map(\.unordered))
    case .object(let o): .object(Dictionary(o.entries.map { ($0.key, $0.value.unordered) }, uniquingKeysWith: { $1 }))
    }
  }
}

extension JSONValue {
  /// A vector's JSON text input (`json`), parsed with JavaScript's semantics.
  var parsedText: OrderedJSON? { string.flatMap(OrderedJSON.parse) }

  /// Nil for JSON null.
  var orNil: JSONValue? { self == .null ? nil : self }

  /// A vector's value as OrderedJSON (keys sorted: for inputs whose key order does not matter).
  var ordered: OrderedJSON {
    switch self {
    case .null: .null
    case .bool(let b): .bool(b)
    case .number(let n): .number(n)
    case .string(let s): .string(s)
    case .array(let a): .array(a.map(\.ordered))
    case .object(let o): .object(JSONObject(o.sorted { $0.key < $1.key }.map { ($0.key, $0.value.ordered) }))
    }
  }

  var strings: [String]? { array?.compactMap(\.string) }
}

/// The `keep` of the vectors that keep pictures (transcript-chat.vectors.test.ts `KEEP`).
let vectorKeep: KeepImage = { image in
  guard image.mediaType != "image/heic" else { return nil }
  let type = image.mediaType.replacingOccurrences(
    of: "/", with: "-", options: [], range: image.mediaType.range(of: "/"))
  return "/tmp/kept/\(type)-\(image.data.jsSlice(0, 8))"
}

// MARK: - TS JSON -> Swift

extension DiffHunk {
  init?(vector j: JSONValue) {
    guard let lines = j["lines"]?.strings else { return nil }
    self.init(oldStart: j["oldStart"]?.int ?? 0, newStart: j["newStart"]?.int ?? 0, lines: lines)
  }
}

extension FileDiff {
  init?(vector j: JSONValue) {
    guard let path = j["path"]?.string else { return nil }
    self.init(
      path: path, hunks: (j["hunks"]?.array ?? []).compactMap(DiffHunk.init(vector:)), added: j["added"]?.int ?? 0,
      removed: j["removed"]?.int ?? 0, truncated: j["truncated"]?.bool ?? false)
  }
}

extension ChatItem {
  init?(vector j: JSONValue) {
    guard let id = j["id"]?.string, let at = j["at"]?.number else { return nil }
    let text = j["text"]?.string ?? ""
    switch j["kind"]?.string {
    case "user":
      self = .user(
        ChatUser(id: id, at: at, text: text, images: j["images"]?.int ?? 0, attachments: j["attachments"]?.strings))
    case "text":
      self = .text(ChatText(id: id, at: at, text: text, parent: j["parent"]?.string, images: j["images"]?.strings))
    case "thinking":
      self = .thinking(ChatThinking(id: id, at: at, text: text, ms: j["ms"]?.number, parent: j["parent"]?.string))
    case "tool":
      self = .tool(
        ChatTool(
          id: id, at: at, parent: j["parent"]?.string, name: j["name"]?.string ?? "", arg: j["arg"]?.string ?? "",
          state: j["state"]?.string.flatMap(ToolState.init(rawValue:)) ?? .running, output: j["output"]?.string,
          input: j["input"]?.string, exit: j["exit"]?.int, diff: j["diff"].flatMap(FileDiff.init(vector:)),
          files: j["files"]?.array?.compactMap(FileDiff.init(vector:)),
          todos: j["todos"]?.array?.compactMap { t in
            t["text"]?.string.map {
              ChatTodo(text: $0, status: t["status"]?.string.flatMap(TodoStatus.init(rawValue:)) ?? .pending)
            }
          }, ms: j["ms"]?.number,
          links: j["links"]?.array?.compactMap { l in
            l["url"]?.string.map { ChatLink(title: l["title"]?.string ?? "", url: $0) }
          }, images: j["images"]?.strings))
    case "system": self = .system(ChatSystem(id: id, at: at, text: text))
    case "unknown": self = .unknown(id: id, at: at)
    default: return nil
    }
  }
}

extension GuiConfigOption {
  init?(vector j: JSONValue) {
    guard let id = j["id"]?.string, let category = j["category"]?.string.flatMap(Category.init(rawValue:)) else {
      return nil
    }
    self.init(
      id: id, category: category, label: j["label"]?.string ?? "", current: j["current"]?.string ?? "",
      values: (j["values"]?.array ?? []).map {
        GuiConfigValue(value: $0["value"]?.string ?? "", label: $0["label"]?.string ?? "")
      },
      hint: j["hint"]?.string)
  }
}

extension GuiPrompt {
  init?(vector j: JSONValue) {
    guard let id = j["id"]?.string else { return nil }
    switch j["kind"]?.string {
    case "permission":
      let options = (j["options"]?.array ?? []).compactMap { o -> GuiPermissionOption? in
        guard let kind = o["kind"]?.string.flatMap(GuiPermissionOption.Kind.init(rawValue:)) else { return nil }
        return GuiPermissionOption(id: o["id"]?.string ?? "", label: o["label"]?.string ?? "", kind: kind)
      }
      let workflow = j["workflow"].map { w in
        GuiWorkflowCall(
          name: w["name"]?.string ?? "",
          phases: (w["phases"]?.array ?? []).map {
            WorkflowPhase(title: $0["title"]?.string ?? "", detail: $0["detail"]?.string)
          })
      }
      self = .permission(
        GuiPermissionPrompt(
          id: id, tool: j["tool"]?.string ?? "", detail: j["detail"]?.string ?? "", options: options,
          diff: j["diff"].flatMap(FileDiff.init(vector:)), files: j["files"]?.array?.compactMap(FileDiff.init(vector:)),
          workflow: workflow))
    case "question":
      let questions = (j["questions"]?.array ?? []).map { q in
        GuiQuestion(
          question: q["question"]?.string ?? "", header: q["header"]?.string,
          options: (q["options"]?.array ?? []).map {
            GuiQuestion.Option(label: $0["label"]?.string ?? "", description: $0["description"]?.string)
          }, multiSelect: q["multiSelect"]?.bool ?? false)
      }
      self = .question(id: id, questions: questions)
    case "plan": self = .plan(id: id, plan: j["plan"]?.string ?? "")
    default: return nil
    }
  }
}

extension GuiEvent {
  init?(vector j: JSONValue) {
    switch j["type"]?.string {
    case "items":
      self = .items(
        (j["changes"]?.array ?? []).compactMap { c in
          guard let index = c["index"]?.int, let item = c["item"].flatMap(ChatItem.init(vector:)) else { return nil }
          return GuiItemChange(index: index, item: item)
        })
    case "reset": self = .reset((j["items"]?.array ?? []).compactMap(ChatItem.init(vector:)))
    case "live":
      self = .live(
        j["live"]?.orNil.map {
          GuiLive(
            kind: $0["kind"]?.string.flatMap(GuiLive.Kind.init(rawValue:)) ?? .text, text: $0["text"]?.string ?? "")
        })
    case "prompt":
      guard let prompt = j["prompt"].flatMap(GuiPrompt.init(vector:)) else { return nil }
      self = .prompt(prompt)
    case "prompt-done": self = .promptDone(id: j["id"]?.string ?? "")
    case "busy": self = .busy(j["busy"]?.bool ?? false, at: j["at"]?.number)
    case "config": self = .config((j["config"]?.array ?? []).compactMap(GuiConfigOption.init(vector:)))
    case "commands":
      self = .commands(
        (j["commands"]?.array ?? []).map {
          GuiCommand(
            name: $0["name"]?.string ?? "", description: $0["description"]?.string ?? "",
            argumentHint: $0["argumentHint"]?.string, kind: $0["kind"]?.string.flatMap(GuiCommand.Kind.init(rawValue:)))
        })
    case "queued":
      self = .queued(
        (j["queued"]?.array ?? []).map { GuiQueued(id: $0["id"]?.string ?? "", text: $0["text"]?.string ?? "") })
    case "failure": self = .failure(j["failure"]?.string)
    default: return nil
    }
  }
}
