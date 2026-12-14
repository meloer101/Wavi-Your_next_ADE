// What a GUI session's agent waits on (PRD F23, Figma 138C / 138D): plain values shaped after src/shared/gui-chat.ts
// (`GuiPrompt`, `GuiAnswer`) and the answering rules of src/renderer/gui/model.ts and Cards.tsx. A workspace's GUI
// sessions fill the store from their GuiSession and answer through it (GuiSessions); the preview fills it with drawn
// prompts. CLI sessions never come here: their agent asks in its TUI (PRD F3).
import AppKit
import Observation

/// One way to answer a permission request, as the agent offers it (`GuiPermissionOption`); its label is the agent's.
struct PermissionOption: Hashable {
  enum Kind {
    case allowOnce
    case allowAlways
    case rejectOnce
    case rejectAlways
  }

  let id: String
  let label: String
  let kind: Kind
}

/// One question of a question prompt (`GuiQuestion`): its text is also the key its answer goes back under.
struct QuestionItem: Hashable {
  struct Option: Hashable {
    let label: String
    var description: String?
  }

  let question: String
  let options: [Option]
  var multiSelect = false
}

/// Something the agent waits on (`GuiPrompt`: a permission, a question, a plan to confirm).
enum PromptState: Identifiable {
  /// `tool` is the agent's tool name (`Bash`, `Edit`); `detail` what it wants to do (a command, a path).
  case permission(id: String, tool: String, detail: String, options: [PermissionOption])
  case question(id: String, questions: [QuestionItem])
  /// The plan the agent wants to carry out (Cards.tsx `PlanCard`).
  case plan(id: String, plan: String)

  var id: String {
    switch self {
    case .permission(let id, _, _, _), .question(let id, _), .plan(let id, _): id
    }
  }
}

/// An answer (`GuiAnswer`): the option chosen, each question's answer by its text (empty when skipped), or what
/// becomes of a plan.
enum PromptAnswer: Equatable {
  enum PlanDecision: String {
    case keepPlanning = "keep-planning"
    case approveAsk = "approve-ask"
    case approveAuto = "approve-auto"
  }

  case permission(id: String, optionID: String)
  case question(id: String, answers: [String: String])
  case plan(id: String, decision: PlanDecision)
}

/// The prompts waiting in each session, first come first shown (`GuiState.prompts`). Observed per read, so a prompt in
/// one session redraws only what shows that session.
@MainActor
@Observable
final class PromptStore {
  private var waiting: [String: [PromptState]] = [:]
  /// Each question prompt's answer in progress, kept while you switch sessions.
  @ObservationIgnored private var flows: [String: QuestionFlow] = [:]
  /// The answers given, in order.
  @ObservationIgnored private(set) var answered: [(session: String, answer: PromptAnswer)] = []
  /// Sends an answer to the session's agent (GuiSessions); unset for the preview.
  @ObservationIgnored var respond: ((String, PromptAnswer) -> Void)?
  /// Each shown card's keys, for the empty composer to hand it ⏎ / Esc / 1–9 / ↑↓ (PromptKeyView sets them).
  @ObservationIgnored private var cardKeys: [String: CardBinding] = [:]
  /// Bumped when a card answered by a mouse click has gone: the session's composer takes the keyboard back (v1.326).
  private var composerFocus: [String: Int] = [:]

  /// The prompt shown in a session's composer slot.
  func prompt(_ session: String) -> PromptState? { waiting[session]?.first }

  /// The call the agent waits on you to allow: the last call when it still runs and a permission waits in the session
  /// (model.ts `waitingToolId`); its row shows the waiting glyph (138C).
  func waitingToolID(_ session: String, _ items: [ChatItemState]) -> String? {
    guard waiting[session]?.contains(where: { if case .permission = $0 { true } else { false } }) == true else {
      return nil
    }
    return Self.lastRunningCall(items)
  }

  /// The last call that is not a task list, when it still runs.
  static func lastRunningCall(_ items: [ChatItemState]) -> String? {
    for item in items.reversed() {
      if case .tool(let tool) = item, tool.todos == nil { return tool.state == .running ? tool.id : nil }
    }
    return nil
  }

  func ask(_ session: String, _ prompt: PromptState) {
    waiting[session, default: []].append(prompt)
  }

  /// What the session's agent waits on now, its whole open set (GuiSession's `prompts`). A card shown here that goes
  /// without an answer from here (the agent dropped it, the phone answered it) while it held the keyboard gives the
  /// keyboard to the composer, which would otherwise fall to the window and take no typing.
  func set(_ session: String, _ prompts: [PromptState]) {
    let open = Set(prompts.map(\.id))
    if let shown = prompt(session), !open.contains(shown.id), cardHasKeyboard(session) {
      composerFocus[session, default: 0] += 1
    }
    for gone in waiting[session] ?? [] where !open.contains(gone.id) { flows[gone.id] = nil }
    waiting[session] = prompts.isEmpty ? nil : prompts
  }

  /// The session's card holds the keyboard: its key view, or its 其他… field.
  private func cardHasKeyboard(_ session: String) -> Bool {
    guard let view = cardKeys[session]?.view, let responder = view.window?.firstResponder else { return false }
    return PromptKeyView.holds(responder, session: session)
  }

  /// Answers the prompt shown; nothing when it is no longer the one shown (answered already). A card's button
  /// clicked with the mouse goes with the card: the composer gets the keyboard back. Not after ⏎ — a second one would
  /// answer the next card unseen (ChatPane.tsx `clickedCard`).
  func answer(_ session: String, _ answer: PromptAnswer, clicked: Bool = false) {
    guard let shown = prompt(session), shown.id == answer.id else { return }
    waiting[session]?.removeFirst()
    flows[shown.id] = nil
    answered.append((session, answer))
    respond?(session, answer)
    if clicked { composerFocus[session, default: 0] += 1 }
  }

  /// How many times the session's composer was asked to take the keyboard back (observed by the composer).
  func composerFocusRequests(_ session: String) -> Int { composerFocus[session] ?? 0 }

  func bindCardKeys(_ session: String, view: NSView, _ handle: @escaping (PromptKey) -> Bool) {
    cardKeys[session] = CardBinding(view: view, handle: handle)
  }

  /// A card's view going away; a newer card's keys stay.
  func unbindCardKeys(_ session: String, view: NSView) {
    if cardKeys[session]?.view === view { cardKeys[session] = nil }
  }

  /// A key from the session's empty composer: the card's when one waits and takes it.
  func composerKey(_ session: String, _ key: PromptKey) -> Bool {
    guard let shown = prompt(session), let handle = cardKeys[session]?.handle else { return false }
    let question = if case .question = shown { true } else { false }
    return key.fromComposer(question: question) && handle(key)
  }

  func flow(_ id: String, _ questions: [QuestionItem]) -> QuestionFlow {
    if let flow = flows[id] { return flow }
    let flow = QuestionFlow(questions)
    flows[id] = flow
    return flow
  }
}

/// A shown card's key view (held weakly) and what its keys do.
private final class CardBinding {
  weak var view: NSView?
  let handle: (PromptKey) -> Bool

  init(view: NSView, handle: @escaping (PromptKey) -> Bool) {
    self.view = view
    self.handle = handle
  }
}

extension PromptAnswer {
  var id: String {
    switch self {
    case .permission(let id, _), .question(let id, _), .plan(let id, _): id
    }
  }
}

/// A permission card's buttons (model.ts `permissionButtons`): the first option of each kind the agent offers.
struct PermissionButtons {
  let reject: PermissionOption?
  let always: PermissionOption?
  let allow: PermissionOption?

  init(_ options: [PermissionOption]) {
    func first(_ kind: PermissionOption.Kind) -> PermissionOption? { options.first { $0.kind == kind } }
    reject = first(.rejectOnce) ?? first(.rejectAlways)
    always = first(.allowAlways)
    allow = first(.allowOnce)
  }

  /// What ⏎ answers (`permissionPrimary`): 允许, else 总是允许 when that is all the agent offers.
  var primary: PermissionOption? { allow ?? always }
}

/// A key a waiting card answers (model.ts `cardKey`): ⏎, Esc, 1–9 and ↑↓, never with ⌘, ⌃ or ⌥. ⇧⏎ is a new line, and
/// a ⏎ or Esc held down does not answer the card that follows the one it answered (PRD v1.326).
enum PromptKey: Equatable {
  case primary
  case dismiss
  case pick(Int)
  case move(Int)

  init?(_ event: NSEvent) {
    guard event.type == .keyDown else { return nil }
    self.init(code: event.keyCode, characters: event.characters, modifiers: event.modifierFlags, held: event.isARepeat)
  }

  init?(code: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags, held: Bool) {
    guard modifiers.intersection([.command, .control, .option]).isEmpty else { return nil }
    switch code {
    case 53:
      guard !held else { return nil }
      self = .dismiss
    case 36, 76:
      guard !held, !modifiers.contains(.shift) else { return nil }
      self = .primary
    case 125: self = .move(1)
    case 126: self = .move(-1)
    default:
      guard let character = characters, character.count == 1, let digit = Int(character), digit >= 1
      else { return nil }
      self = .pick(digit - 1)
    }
  }

  /// Whether the empty composer hands this key to the card (ChatPane.tsx `routeCardKey`): ⏎ and Esc always, digits
  /// and arrows only to a question (as Claude's TUI).
  func fromComposer(question: Bool) -> Bool {
    switch self {
    case .primary, .dismiss: true
    case .pick, .move: question
    }
  }
}

/// A question card's answer in progress (Cards.tsx `QuestionCard`): the step, each step's choice and the highlighted
/// row; 其他… is the row after the options.
@MainActor
@Observable
final class QuestionFlow {
  enum Choice: Equatable {
    case options([Int])
    case other(String)
  }

  /// What ⏎ or a button did.
  enum Outcome: Equatable {
    case none
    /// The card stays: on to the next question, or 其他… taking the keyboard.
    case handled
    case answered([String: String])
  }

  let questions: [QuestionItem]
  private(set) var step = 0
  private(set) var choices: [Int: Choice] = [:]
  private(set) var focused = 0
  /// What is written in 其他…, per step: it stays while an option is picked (Cards.tsx `typed`).
  private(set) var typed: [Int: String] = [:]
  /// Counts the times 其他… asked for the keyboard (picked by its number, or by ⏎ on its row).
  private(set) var otherFocus = 0

  init(_ questions: [QuestionItem]) { self.questions = questions }

  var question: QuestionItem? { questions.indices.contains(step) ? questions[step] : nil }
  var choice: Choice? { choices[step] }
  /// The rows: the options and 其他….
  var count: Int { (question?.options.count ?? 0) + 1 }
  var isLast: Bool { step >= questions.count - 1 }
  var otherText: String { typed[step] ?? "" }

  func picked(_ index: Int) -> Bool {
    switch choice {
    case .options(let indexes): indexes.contains(index)
    case .other: index == count - 1
    case nil: false
    }
  }

  /// A click or a number: one question replaces its choice, a multi-select toggles (`pickChoice`).
  func choose(_ index: Int) {
    guard let question, index < count else { return }
    choices[step] = Self.pick(question, choice, index, typed: otherText)
    focused = index
    if case .other = choices[step] { otherFocus += 1 }
  }

  /// ↑↓, wrapping (`stepIndex`). One answer: the highlight is what ⏎ takes, so moving drops the pick.
  func move(_ delta: Int) {
    focused = (focused + delta + count) % count
    if question?.multiSelect == false, choice != nil { choices[step] = nil }
  }

  /// Typing in 其他… picks it; emptied, nothing is picked.
  func type(_ text: String) {
    typed[step] = text
    choices[step] = text.isEmpty ? nil : .other(text)
    focused = count - 1
  }

  /// Esc in 其他…: clears what is written there (true), or with nothing written the card skips (false).
  func clearOther() -> Bool {
    guard !otherText.isEmpty else { return false }
    typed[step] = nil
    choices[step] = nil
    return true
  }

  /// ⏎ in 其他…: what is written there is the answer, not an option picked since; with nothing written, as 提交.
  func submitOther() -> Outcome {
    if !otherText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { choices[step] = .other(otherText) }
    return submit()
  }

  /// 下一题 / 提交 and ⏎ in 其他…: the next question once this one is answered, or every answer at the last.
  func submit() -> Outcome {
    guard question != nil else { return .none }
    if !isLast {
      guard choice != nil else { return .none }
      step += 1
      focused = 0
      return .handled
    }
    return answers(choices).map(Outcome.answered) ?? .none
  }

  /// ⏎ and the primary button: with nothing picked yet, the highlighted row is the answer (Figma 138D: option 1
  /// highlighted); on 其他… it takes the keyboard instead.
  func primary() -> Outcome {
    guard let question else { return .none }
    if choice != nil || question.multiSelect || focused >= count { return submit() }
    let next = Self.pick(question, nil, focused, typed: otherText)
    if case .other = next {
      choose(focused)
      return .handled
    }
    var all = choices
    all[step] = next
    choices = all
    if !isLast {
      step += 1
      focused = 0
      return .handled
    }
    return answers(all).map(Outcome.answered) ?? .none
  }

  /// Every question's answer (`questionAnswers`), or nil while one has none.
  private func answers(_ choices: [Int: Choice]) -> [String: String]? {
    var answers: [String: String] = [:]
    for (index, question) in questions.enumerated() {
      guard let answer = Self.answer(question, choices[index]) else { return nil }
      answers[question.question] = answer
    }
    return answers
  }

  /// One question's answer (`questionAnswer`): the option labels in order, joined with 「, 」, or the text typed.
  private static func answer(_ question: QuestionItem, _ choice: Choice?) -> String? {
    switch choice {
    case .other(let text):
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? nil : trimmed
    case .options(let indexes):
      let labels = indexes.sorted().compactMap {
        question.options.indices.contains($0) ? question.options[$0].label : nil
      }
      return labels.isEmpty ? nil : labels.joined(separator: ", ")
    case nil:
      return nil
    }
  }

  private static func pick(_ question: QuestionItem, _ current: Choice?, _ index: Int, typed: String) -> Choice {
    if index >= question.options.count { return .other(typed) }
    guard question.multiSelect else { return .options([index]) }
    guard case .options(let picked) = current else { return .options([index]) }
    return .options(picked.contains(index) ? picked.filter { $0 != index } : picked + [index])
  }
}
