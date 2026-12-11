// The 任务 board's boxes (not drawn in 139; the Electron board's behaviour with system controls): 「贴一张」, the new-card
// box (src/renderer/tasks/Compose.tsx: the first paragraph is the title, the rest the body, ⏎ pastes, ⇧⏎ a new line,
// Esc drops it; below: the project when there are several and the card's leader or 暂不派发, none for a sub-card);
// the card's detail (Detail.tsx, 114B: title and body edited in place, its children, 停止 and 进入会话); and
// 派给主理人… (Redispatch.tsx).
import AppKit
import SwiftUI
import WaviKit

struct TaskComposeBox: View {
  let model: TaskBoardModel
  let state: TaskComposeState
  let leaders: [CliAgent]
  /// The card was made: the board takes the keyboard back and starts its leader, if one was chosen.
  let onPasted: (TaskCard, CliAgent?) -> Void

  @State private var text = ""
  @State private var project: String = ""
  @State private var leader: String = UserDefaults.standard.string(forKey: Self.leaderKey) ?? Self.none
  @State private var busy = false

  static let width: CGFloat = 460
  static let leaderKey = "taskBoard.leader"
  static let projectKey = "taskBoard.project"
  static let none = "none"

  private var child: Bool { state.parentId != nil }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      TaskComposeField(text: $text, placeholder: String(localized: "任务标题"), send: paste, cancel: cancel)
        .frame(height: 76)
      HStack(spacing: 8) {
        if !child {
          if model.projects.count > 1 {
            Picker(selection: $project) {
              ForEach(model.projects, id: \.id) { Text(verbatim: $0.name).tag($0.id) }
            } label: {
              Text("项目")
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel(Text("项目"))
          }
          Picker(selection: $leader) {
            ForEach(leaders, id: \.self) { agent in
              Text(verbatim: agent.spec.label).tag(agent.rawValue)
            }
            if !leaders.isEmpty { Divider() }
            Text("暂不派发").tag(Self.none)
          } label: {
            Text("主理人")
          }
          .labelsHidden()
          .fixedSize()
          .accessibilityLabel(Text("主理人"))
        }
        Spacer()
        Button(action: paste) {
          Image(systemName: "arrow.up")
            .font(.system(size: 13, weight: .semibold))
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.circle)
        .disabled(busy || TaskCardText.split(text) == nil)
        .help(Text("贴上"))
        .accessibilityLabel(Text("贴上"))
      }
      .controlSize(.small)
    }
    .padding(12)
    .frame(width: Self.width)
    .background {
      let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
      shape.fill(Color(nsColor: .dynamic(light: .white, dark: TaskNoteStyle.rgb(0x262628))))
        .overlay(shape.strokeBorder(TaskNoteStyle.border, lineWidth: 1))
        .shadow(color: TaskNoteStyle.pinShadow, radius: 12, y: 6)
    }
    .position(place)
    .onAppear {
      let remembered = UserDefaults.standard.string(forKey: Self.projectKey)
      project =
        model.projects.contains(where: { $0.id == remembered })
        ? remembered ?? "" : model.projects.first?.id ?? ""
      if leader != Self.none, !leaders.contains(where: { $0.rawValue == leader }) { leader = Self.none }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text("贴一张"))
  }

  /// The box's centre: at the click (its top-left there) or the canvas's middle, kept inside the canvas.
  private var place: CGPoint {
    let size = model.size
    let half = CGSize(width: Self.width / 2, height: 64)
    let wanted =
      state.pos != nil || state.parentId != nil
      ? CGPoint(x: state.at.x + half.width, y: state.at.y + half.height) : state.at
    return CGPoint(
      x: min(max(wanted.x, half.width + 16), max(half.width + 16, size.width - half.width - 16)),
      y: min(max(wanted.y, half.height + 16), max(half.height + 16, size.height - half.height - 16)))
  }

  private func paste() {
    guard !busy, let split = TaskCardText.split(text) else { return }
    let projectId = state.parentId.flatMap { id in model.tasks.first { $0.id == id }?.projectId } ?? project
    guard !projectId.isEmpty else { return }
    busy = true
    let draft = TaskDraft(
      projectId: projectId, title: split.title, parentId: state.parentId,
      body: split.body.isEmpty ? nil : split.body, pos: state.pos)
    let agent = child ? nil : leaders.first { $0.rawValue == leader }
    Task {
      defer { busy = false }
      guard let made = await model.create(draft) else { return }
      if !child {
        UserDefaults.standard.set(projectId, forKey: Self.projectKey)
        UserDefaults.standard.set(leader, forKey: Self.leaderKey)
      }
      model.selected = [made.id]
      model.compose = nil
      onPasted(made, agent)
    }
  }

  private func cancel() {
    model.compose = nil
    model.problem = nil
  }
}

/// The box's text: the GUI composer's text view, ⏎ pastes, ⇧⏎ a new line, Esc drops the box.
struct TaskComposeField: NSViewRepresentable {
  @Binding var text: String
  let placeholder: String
  let send: () -> Void
  let cancel: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = FocusingScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.borderType = .noBorder
    let view = ComposerTextView()
    view.identifier = NSUserInterfaceItemIdentifier("taskBoard.compose")
    view.delegate = context.coordinator
    view.isRichText = false
    view.importsGraphics = false
    view.allowsUndo = true
    view.drawsBackground = false
    view.font = TaskField.font
    view.textColor = .labelColor
    view.textContainerInset = .zero
    view.textContainer?.lineFragmentPadding = 0
    view.textContainer?.widthTracksTextView = true
    view.isVerticallyResizable = true
    view.isHorizontallyResizable = false
    view.autoresizingMask = [.width]
    view.defaultParagraphStyle = TaskField.paragraph
    view.typingAttributes = [
      .font: TaskField.font, .paragraphStyle: TaskField.paragraph, .foregroundColor: NSColor.labelColor,
    ]
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.placeholder = placeholder
    view.string = text
    view.actions = actions
    scroll.documentView = view
    return scroll
  }

  /// Esc is "stop" for a composer that is busy: here it always drops the box.
  private var actions: ComposerActions {
    ComposerActions(send: send, busy: { true }, stop: cancel)
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let view = scroll.documentView as? ComposerTextView else { return }
    context.coordinator.text = $text
    view.actions = actions
    if view.string != text, !view.hasMarkedText() { view.string = text }
  }

  @MainActor
  final class Coordinator: NSObject, NSTextViewDelegate {
    var text: Binding<String>

    init(text: Binding<String>) { self.text = text }

    func textDidChange(_ notification: Notification) {
      guard let view = notification.object as? NSTextView else { return }
      text.wrappedValue = view.string
    }
  }
}

/// A card's detail (Detail.tsx, Figma 114B): its state, title and body edited in place, its children, the session's
/// 停止 and 进入会话.
struct TaskDetail: View {
  let model: TaskBoardModel
  let cardId: String
  let cards: [TaskCardState]
  let editsTitle: Bool
  let enterSession: (String) -> Void
  let stopSession: (String) -> Void

  @State private var title = ""
  @State private var notes = ""
  @FocusState private var titleFocused: Bool

  private var card: TaskCardState? { cards.first { $0.id == cardId } }

  var body: some View {
    if let card {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 6) {
          StatusGlyph(status: card.state.glyph)
          Text(verbatim: "#\(Int(card.task.seq))").monospacedDigit().foregroundStyle(.secondary)
          Text(verbatim: card.state.word)
          if let session = card.session {
            AgentMark(agent: session.agent)
            Text(verbatim: session.title).foregroundStyle(.secondary).lineLimit(1)
          }
          Spacer(minLength: 8)
          if let id = card.task.sessionId, card.session != nil {
            if card.state == .working {
              Button("停止") { stopSession(id) }
            }
            Button("进入会话") {
              model.detail = nil
              enterSession(id)
            }
            .keyboardShortcut(.return, modifiers: [])
          }
        }
        .font(.system(size: 13))
        .controlSize(.small)
        TextField(text: $title, prompt: Text("任务标题")) {
          Text("标题")
        }
        .textFieldStyle(.plain)
        .font(.system(size: 15, weight: .semibold))
        .focused($titleFocused)
        .onSubmit(save)
        TextEditor(text: $notes)
          .font(.system(size: 13))
          .scrollContentBackground(.hidden)
          .frame(minHeight: 60, maxHeight: 160)
          .overlay(alignment: .topLeading) {
            if notes.isEmpty {
              Text("说明").font(.system(size: 13)).foregroundStyle(.tertiary).allowsHitTesting(false)
            }
          }
          .accessibilityLabel(Text("说明"))
        if let project = model.projects.first(where: { $0.id == card.task.projectId }) {
          Text(verbatim: project.name).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        let children = cards.filter { $0.task.parentId == cardId }
        if !children.isEmpty {
          Divider()
          Text("子任务").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
          ForEach(children) { child in
            HStack(spacing: 6) {
              StatusGlyph(status: child.state.glyph)
              Text(verbatim: "#\(Int(child.task.seq))").monospacedDigit().foregroundStyle(.secondary)
              Text(verbatim: child.task.title).lineLimit(1)
              Spacer()
              if let agent = child.session?.agent { AgentMark(agent: agent) }
            }
            .font(.system(size: 13))
            .accessibilityElement(children: .combine)
            .accessibilityValue(Text(verbatim: child.state.word))
          }
        }
        if let note = card.task.note, !note.isEmpty {
          Divider()
          Text(verbatim: note).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(4)
        }
      }
      .padding(16)
      .frame(width: 380)
      .onAppear {
        title = card.task.title
        notes = card.task.body
        if editsTitle { titleFocused = true }
      }
      .onDisappear {
        save()
        model.detailEditsTitle = false
      }
    }
  }

  private func save() {
    guard let card else { return }
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let body = notes
    var patch = TaskPatch()
    if !title.isEmpty, title != card.task.title { patch.title = title }
    if body != card.task.body { patch.body = body }
    guard patch.title != nil || patch.body != nil else { return }
    Task { await model.update(cardId, patch) }
  }
}

/// 派给主理人… (Redispatch.tsx): which CLI leads this card.
struct TaskRedispatch: View {
  let card: TaskCard
  let leaders: [CliAgent]
  let dispatch: (CliAgent) -> Void
  @State private var agent: CliAgent?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("把 #\(Int(card.seq)) 派给主理人").font(.system(size: 13, weight: .semibold))
      if leaders.isEmpty {
        Text("没找到装了的 CLI").foregroundStyle(.secondary)
      } else {
        Picker(selection: $agent) {
          ForEach(leaders, id: \.self) { Text(verbatim: $0.spec.label).tag(Optional($0)) }
        } label: {
          Text("主理人")
        }
        .labelsHidden()
        HStack {
          Spacer()
          Button("派发") {
            if let agent = agent ?? leaders.first { dispatch(agent) }
          }
          .keyboardShortcut(.defaultAction)
        }
      }
    }
    .padding(16)
    .frame(width: 280)
    .onAppear { agent = leaders.first }
  }
}

/// The box opens with the keyboard in it. SwiftUI puts the field in the window a runloop turn or more after
/// makeNSView, so the field takes the keyboard when it arrives there, not on the next turn after it is made (where the
/// window could still be nil and the box opened without a caret).
private final class FocusingScrollView: NSScrollView {
  private var focused = false

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard !focused, window != nil else { return }
    focused = true
    // After the update that inserted it, so nothing in the same pass takes the keyboard back.
    DispatchQueue.main.async { [weak self] in
      guard let self, let window = self.window, let field = self.documentView else { return }
      window.makeFirstResponder(field)
    }
  }
}
