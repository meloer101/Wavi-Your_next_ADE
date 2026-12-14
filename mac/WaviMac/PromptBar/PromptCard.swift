// The prompt bar (Figma 138C2 permission, 138D2 question; src/renderer/gui/Cards.tsx): while the agent waits on you, a
// glass card above the composer, which stays usable (PRD v1.324 ① / v1.327 ③), the status glyph its only colour. Permission: the command (or the change to the
// files, 147G), 拒绝 · 总是允许 · 允许.
// Question: numbered options, 其他…, 跳过 · 下一题 / 提交. Keys as model.ts `cardKey`: ⏎ the primary button, Esc 拒绝 /
// 跳过, 1–9 pick and ↑↓ move on a question; in 其他… keys are text, ⏎ submits what is written, Esc clears it, then
// skips; a key an input method composes with is the input method's. The empty composer hands the card ⏎ and Esc (and
// on a question 1–9 and ↑↓); ⇧⏎ and a held ⏎ or Esc answer nothing. A card answered by a mouse click gives the
// keyboard back to the composer, one answered by ⏎ does not (PRD v1.326).
import AppKit
import SwiftUI
import WaviKit

struct PromptCard: View {
  let sessionID: String
  let prompt: PromptState
  let agent: AgentMarkKind
  @Environment(PromptStore.self) private var prompts
  @Environment(ChatStore.self) private var chats

  var body: some View {
    card
      .background(SessionMarker(id: "\(Self.markerPrefix)\(sessionID)"))
      .environment(\.promptSession, sessionID)
  }

  /// The answer came from a mouse click on one of the card's buttons (a SwiftUI button acts on the mouse-up).
  private static var clicked: Bool { NSApp.currentEvent?.type == .leftMouseUp }

  /// The identifier prefix of the view that names the card's session (for the checks: which session's card shows).
  static let markerPrefix = "prompt-card "

  @ViewBuilder private var card: some View {
    switch prompt {
    case .permission(let id, let tool, let detail, let options):
      PermissionCard(
        title: Self.title(agent: agent, tool: tool), detail: detail,
        files: chats.session(sessionID).permissionFiles[id] ?? [], buttons: PermissionButtons(options)
      ) { option in
        prompts.answer(sessionID, .permission(id: id, optionID: option.id), clicked: Self.clicked)
      }
    case .question(let id, let questions):
      QuestionCard(flow: prompts.flow(id, questions)) { answers in
        prompts.answer(sessionID, .question(id: id, answers: answers), clicked: Self.clicked)
      }
    case .plan(let id, let plan):
      PlanCard(plan: plan) { decision in
        prompts.answer(sessionID, .plan(id: id, decision: decision), clicked: Self.clicked)
      }
    }
  }

  /// The card's title (model.ts `permissionTitle`), naming the agent as the card does: its name without 「Code」 / 「CLI」.
  private static func title(agent: AgentMarkKind, tool: String) -> Text {
    let name = Self.name(agent)
    switch tool {
    case "Bash", "commandExecution", "execute": return Text("\(name) 要运行一条命令")
    case "Edit", "MultiEdit", "Write", "NotebookEdit", "fileChange", "edit": return Text("\(name) 要修改文件")
    case "Read", "read": return Text("\(name) 要读取文件")
    case "WebFetch", "WebSearch", "fetch": return Text("\(name) 要访问网络")
    case "": return Text("\(name) 要你确认")
    default: return Text("\(name) 要使用 \(tool)")
    }
  }

  private static func name(_ agent: AgentMarkKind) -> String {
    guard let label = agent.cli?.spec.label else { return "" }
    return label.replacing(/\s+(Code|CLI)$/.ignoresCase(), with: "")
  }
}

/// Figma 138C: the command, then 拒绝 · 总是允许 · 允许; a button shows only when the agent offers its option.
private struct PermissionCard: View {
  let title: Text
  let detail: String
  /// Figma 147G: the change it asks to make, drawn as the transcript draws one, in place of the path.
  let files: [FileDiffState]
  let buttons: PermissionButtons
  let choose: (PermissionOption) -> Void

  var body: some View {
    PromptFrame(title: title, label: "等你确认") {
      if !files.isEmpty {
        ScrollView {
          VStack(spacing: 8) {
            ForEach(files, id: \.path) { DiffBlockView(diff: $0) }
          }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 280)
        .fixedSize(horizontal: false, vertical: true)
      } else if !detail.isEmpty {
        // A long command scrolls inside the block, 160 high at most (Chat.module.css `.cardDetail`); a short one is as
        // high as its lines (138C: one line, 32 high). The fixed size asks the scroll view for its content's height.
        ScrollView { command }
          .scrollBounceBehavior(.basedOnSize)
          .frame(maxHeight: 160)
          .fixedSize(horizontal: false, vertical: true)
          .background(.fill.quinary, in: .rect(cornerRadius: 8))
      }
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        if let reject = buttons.reject {
          Button("拒绝") { choose(reject) }
        }
        if let always = buttons.always, always != buttons.primary {
          Button("总是允许") { choose(always) }
            .help(Text(verbatim: always.label))
        }
        if let primary = buttons.primary {
          Button(primary == buttons.always ? "总是允许" : "允许") { choose(primary) }
            .buttonStyle(.borderedProminent)
        }
      }
    }
    .background(PromptKeys(handle: key))
  }

  private var command: some View {
    Text(verbatim: detail)
      .font(ChatFont.code)
      .lineSpacing(2)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
  }

  /// ⏎ 允许 (`permissionPrimary`), Esc 拒绝; numbers and arrows are a question's only.
  private func key(_ key: PromptKey) -> Bool {
    let option =
      switch key {
      case .primary: buttons.primary
      case .dismiss: buttons.reject
      case .pick, .move: PermissionOption?.none
      }
    guard let option else { return false }
    choose(option)
    return true
  }
}

/// The plan the agent wants to carry out (Cards.tsx `PlanCard`): its heading as the title, the rest below, then
/// 继续规划 · 批准，编辑时问我 · 批准并自动接受编辑 (⏎).
private struct PlanCard: View {
  let plan: String
  let decide: (PromptAnswer.PlanDecision) -> Void

  var body: some View {
    let parts = Self.parts(plan)
    PromptFrame(title: parts.title, label: "等你确认计划") {
      if !parts.body.isEmpty {
        ScrollView {
          AgentTextView(text: AgentText(parts.body))
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 240)
        .fixedSize(horizontal: false, vertical: true)
      }
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        Button("继续规划") { decide(.keepPlanning) }
        Button("批准，编辑时问我") { decide(.approveAsk) }
        Button("批准并自动接受编辑") { decide(.approveAuto) }
          .buttonStyle(.borderedProminent)
      }
    }
    .background(PromptKeys(handle: key))
  }

  /// ⏎ approves with edits accepted, as the reference's primary button.
  private func key(_ key: PromptKey) -> Bool {
    guard key == .primary else { return false }
    decide(.approveAuto)
    return true
  }

  /// model.ts `planParts`: a first-line heading (without 「计划：」 / 「Plan:」) is the title, else 计划.
  static func parts(_ plan: String) -> (title: Text, body: String) {
    let lines = plan.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    guard let at = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
      return (Text("计划"), "")
    }
    let first = lines[at].trimmingCharacters(in: .whitespaces)
    guard let heading = first.firstMatch(of: /^#{1,6}\s+(.*)$/) else {
      return (Text("计划"), lines[at...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }
    let name = String(heading.1).replacing(/^(?:计划[:：]|[Pp][Ll][Aa][Nn]:)\s*/, with: "")
      .trimmingCharacters(in: .whitespaces)
    let body = lines[(at + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return (name.isEmpty ? Text("计划") : Text(verbatim: name), body)
  }
}

/// Figma 138D: the question as the title, its numbered options (the highlighted one on a fill), 其他…, 跳过 · 下一题.
private struct QuestionCard: View {
  let flow: QuestionFlow
  let answer: ([String: String]) -> Void

  var body: some View {
    if let question = flow.question {
      PromptFrame(title: Text(verbatim: question.question), label: "等你回答") {
        VStack(spacing: 2) {
          ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
            OptionRow(
              number: index + 1, option: option, highlighted: flow.focused == index, picked: flow.picked(index)
            )
            .onTapGesture { flow.choose(index) }
          }
        }
        OtherField(
          text: flow.otherText, focusRequest: flow.otherFocus, typed: flow.type,
          submit: { finish(flow.submitOther()) },
          escape: { if !flow.clearOther() { answer([:]) } }
        )
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background {
          let box = RoundedRectangle(cornerRadius: 6)
          box.fill(Color(nsColor: .promptField))
            .overlay(box.strokeBorder(Color(nsColor: .promptFieldEdge), lineWidth: 1))
        }
        .background {
          if flow.focused == question.options.count {
            RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .promptHighlight)).padding(-4)
          }
        }
        HStack(spacing: 8) {
          Spacer(minLength: 0)
          Button("跳过") { answer([:]) }
          Button(flow.isLast ? "提交回答" : "下一题") { finish(flow.primary()) }
            .buttonStyle(.borderedProminent)
        }
      }
      .background(PromptKeys(handle: key))
    }
  }

  private func finish(_ outcome: QuestionFlow.Outcome) {
    if case .answered(let answers) = outcome { answer(answers) }
  }

  private func key(_ key: PromptKey) -> Bool {
    switch key {
    case .primary:
      let outcome = flow.primary()
      finish(outcome)
      return outcome != .none
    case .dismiss:
      answer([:])
      return true
    case .pick(let index):
      guard index < flow.count else { return false }
      flow.choose(index)
      return true
    case .move(let delta):
      flow.move(delta)
      return true
    }
  }
}

/// One option: its number, label and description on one line; a check when it is picked.
private struct OptionRow: View {
  let number: Int
  let option: QuestionItem.Option
  let highlighted: Bool
  let picked: Bool

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(verbatim: "\(number)")
        .fontWeight(.medium)
        .foregroundStyle(.secondary)
        .frame(width: 12, alignment: .leading)
      Text(verbatim: option.label)
      if let description = option.description {
        Text(verbatim: description).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
      if picked {
        Image(systemName: "checkmark").fontWeight(.medium)
      }
    }
    .chatBodyFont()
    .lineSpacing(2)
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .background(highlighted ? Color(nsColor: .promptHighlight) : .clear, in: .rect(cornerRadius: 8))
    .contentShape(.rect)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
  }
}

/// The card: the waiting glyph and title, the content, on one glass panel like the composer's.
private struct PromptFrame<Content: View>: View {
  let title: Text
  let label: LocalizedStringKey
  @ViewBuilder let content: Content
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        StatusGlyph(status: .waiting)
        title
          .font(.system(size: 13, weight: .semibold))
          .fixedSize(horizontal: false, vertical: true)
      }
      content
    }
    .padding(.horizontal, 14)
    // 16 above the title, 12 under the buttons (138C2: the title's middle 23.5 under the card's top edge).
    .padding(.top, 16)
    .padding(.bottom, 12)
    .frame(maxWidth: .infinity, alignment: .leading)
    // The composer's glass (Composer.swift).
    .composerGlass(colorScheme)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(label))
  }
}

/// 其他…: a system text field. Typing picks it; ⏎ submits, Esc clears it (then skips); while an input method composes,
/// ⏎ only ends the composition.
private struct OtherField: NSViewRepresentable {
  let text: String
  /// Changes when 其他… should take the keyboard.
  let focusRequest: Int
  let typed: (String) -> Void
  let submit: () -> Void
  let escape: () -> Void
  @Environment(\.promptSession) private var session

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> OtherTextField {
    let field = OtherTextField()
    field.session = session
    field.placeholderString = String(ui: "其他…")
    // The field's look is drawn around it (138D2: a filled box, a hairline in light), not the bezel's grey on glass.
    field.isBezeled = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = .systemFont(ofSize: 13)
    field.lineBreakMode = .byTruncatingTail
    field.cell?.isScrollable = true
    field.usesSingleLineMode = true
    field.delegate = context.coordinator
    field.stringValue = text
    context.coordinator.focusRequest = focusRequest
    return field
  }

  func updateNSView(_ field: OtherTextField, context: Context) {
    context.coordinator.parent = self
    field.session = session
    let editor = field.currentEditor() as? NSTextView
    if field.stringValue != text, editor?.hasMarkedText() != true { field.stringValue = text }
    if context.coordinator.focusRequest != focusRequest {
      context.coordinator.focusRequest = focusRequest
      DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
    }
  }

  @MainActor
  final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: OtherField
    var focusRequest = 0

    init(_ parent: OtherField) { self.parent = parent }

    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      parent.typed(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      switch selector {
      case #selector(NSResponder.insertNewline(_:)):
        // A ⏎ that reaches here with text still marked was not taken by an input method: it ends the composition.
        if textView.hasMarkedText() {
          textView.unmarkText()
        } else {
          parent.submit()
        }
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        guard !textView.hasMarkedText() else { return false }
        parent.escape()
        return true
      default:
        return false
      }
    }
  }
}

final class OtherTextField: NSTextField {
  /// The session whose card this is (PromptKeyView.holds).
  var session = ""
}

/// Takes the card's keys: a view behind the card that holds the keyboard while the card is shown, unless something
/// else (the sidebar, a field) has it. A key it does not use goes on up the responder chain.
/// An empty view carrying an identifier, so an AppKit walk of the window can tell which session's card (or chat
/// screen, SessionDetail) is shown.
struct SessionMarker: NSViewRepresentable {
  let id: String

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    view.identifier = NSUserInterfaceItemIdentifier(id)
    return view
  }

  func updateNSView(_ view: NSView, context: Context) { view.identifier = NSUserInterfaceItemIdentifier(id) }
}

private struct PromptKeys: NSViewRepresentable {
  let handle: (PromptKey) -> Bool
  @Environment(\.promptSession) private var session
  @Environment(PromptStore.self) private var prompts

  func makeNSView(context: Context) -> PromptKeyView {
    let view = PromptKeyView()
    updateNSView(view, context: context)
    return view
  }

  /// The card's keys, also for the session's empty composer.
  func updateNSView(_ view: PromptKeyView, context: Context) {
    view.handle = handle
    view.session = session
    view.prompts = prompts
    prompts.bindCardKeys(session, view: view) { [weak view] key in view?.handle(key) ?? false }
  }

  static func dismantleNSView(_ view: PromptKeyView, coordinator: ()) {
    view.prompts?.unbindCardKeys(view.session, view: view)
  }
}

final class PromptKeyView: NSView {
  var handle: (PromptKey) -> Bool = { _ in false }
  var session = ""
  weak var prompts: PromptStore?

  /// Whether the keyboard is on `session`'s card: its key view, or the field editor of its 其他….
  static func holds(_ responder: NSResponder?, session: String) -> Bool {
    if let view = responder as? PromptKeyView { return view.session == session }
    if let editor = responder as? NSTextView, let field = (editor.delegate as AnyObject?) as? OtherTextField {
      return field.session == session
    }
    return false
  }

  override var acceptsFirstResponder: Bool { true }

  override func keyDown(with event: NSEvent) {
    if let key = PromptKey(event), handle(key) { return }
    super.keyDown(with: event)
  }

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
  }

  /// A card that appears takes the keyboard when nothing holds it, as when the composer it replaces had it.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    DispatchQueue.main.async { [weak self] in
      guard let self, let window, window.firstResponder === window || window.firstResponder == nil else { return }
      window.makeFirstResponder(self)
    }
  }
}

extension NSColor {
  /// The highlighted row of a question (Figma 138D2 「Option 1」): #E6E6E6 on the light card, #141414 on the dark one
  /// (sampled: #141414 on the card's #131313). Fixed values: a white fill over the dark glass came out lighter (#1A on
  /// #0E), the wrong way round.
  static let promptHighlight = NSColor.dynamic(
    light: NSColor(srgbRed: 0xE6 / 255, green: 0xE6 / 255, blue: 0xE6 / 255, alpha: 1),
    dark: NSColor(srgbRed: 0x14 / 255, green: 0x14 / 255, blue: 0x14 / 255, alpha: 1))
  /// 其他…'s field (138D2): white with a #E5E5E5 hairline on the light card, #2B2B2B on the dark one.
  static let promptField = NSColor.dynamic(
    light: .white, dark: NSColor(srgbRed: 0x2B / 255, green: 0x2B / 255, blue: 0x2B / 255, alpha: 1))
  static let promptFieldEdge = NSColor.dynamic(
    light: NSColor(srgbRed: 0xE5 / 255, green: 0xE5 / 255, blue: 0xE5 / 255, alpha: 1), dark: .clear)
}

extension EnvironmentValues {
  /// The session whose card this is (PromptCard), for the card's keys.
  @Entry var promptSession = ""
}
