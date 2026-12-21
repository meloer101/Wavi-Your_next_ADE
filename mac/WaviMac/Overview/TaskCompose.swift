// The 任务 board's boxes (not drawn in 139; the Electron board's behaviour with system controls): the text field the
// list's new-task row and the menu bar panel write in (TaskComposeField: ⏎ sends, ⌘⏎ sends and hands the card on, ⇧⏎
// a new line, Esc clears); the card's detail (Detail.tsx, 114B: title and body edited in place, its children, 停止 and
// 进入会话); and the agent picker of 交给 agent… and 派给主理人… (Redispatch.tsx, PRD v1.371) with the model and effort
// remembered per agent.
import AppKit
import SwiftUI
import WaviKit

/// The model (and, under `effortsKey`, the effort) picked per agent for a card's agent, remembered on this Mac
/// (picks.ts `leaderPicks.models` / `.efforts`); absent means 默认. 交给 agent… and 派给主理人… share them.
enum LeaderModels {
  static let key = "taskBoard.leaderModels"
  static let effortsKey = "taskBoard.leaderEfforts"
  /// The agent picked last, which the next picker opens on.
  static let agentKey = "taskBoard.leader"

  static func saved(_ key: String = key) -> [String: String] {
    (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
  }

  static func save(_ picks: [String: String], _ key: String = key) { UserDefaults.standard.set(picks, forKey: key) }
}

/// What a card's agent starts with beyond its agent; nil passes none (默认).
struct LeaderOptions: Equatable {
  var model: String?
  var effort: String?
}

/// The picker's choice: the agent, its model and its effort. It opens on the agent picked last with that agent's
/// remembered model and effort, each only while its menu still lists it (LeaderPickers.tsx `optionsOf`); confirming
/// writes them back (`remember`), so the next picker opens on them.
@MainActor
@Observable
final class TaskAgentPick {
  private(set) var agent: CliAgent?
  /// The model picked, as remembered (shown as 默认 while the agent's menu does not list it).
  var model: String?
  var effort: String?
  /// Each agent's models under 默认, once asked.
  private(set) var listed: [CliAgent: [GuiConfigValue]] = [:]

  func start(_ agents: [CliAgent]) {
    let last = UserDefaults.standard.string(forKey: LeaderModels.agentKey)
    choose(agents.first { $0.rawValue == last } ?? agents.first)
  }

  func choose(_ agent: CliAgent?) {
    self.agent = agent
    guard let agent else { return }
    model = LeaderModels.saved()[agent.rawValue]
    effort = LeaderPicks.usedPick(
      LeaderModels.saved(LeaderModels.effortsKey)[agent.rawValue], offered: LeaderPicks.efforts(agent))
  }

  /// Asks the agent's models once (a CLI without a model flag has none).
  func load(_ agent: CliAgent, models: (CliAgent) async -> [GuiConfigValue]) async {
    guard agent.spec.modelFlag != nil, listed[agent] == nil else { return }
    listed[agent] = LeaderPicks.models(agent, probed: await models(agent))
  }

  /// The model the menu shows: the remembered one while it is listed, else 默认.
  var shownModel: String? {
    agent.flatMap { LeaderPicks.usedPick(model, offered: (listed[$0] ?? []).map(\.value)) }
  }

  /// What is passed on the command line.
  var options: LeaderOptions {
    guard let agent else { return LeaderOptions() }
    return LeaderOptions(model: shownModel, effort: LeaderPicks.usedPick(effort, offered: LeaderPicks.efforts(agent)))
  }

  /// The picks become the ones the next picker opens on.
  func remember() {
    guard let agent else { return }
    var models = LeaderModels.saved()
    models[agent.rawValue] = shownModel ?? (listed[agent] == nil ? model : nil)
    LeaderModels.save(models)
    var efforts = LeaderModels.saved(LeaderModels.effortsKey)
    efforts[agent.rawValue] = options.effort
    LeaderModels.save(efforts, LeaderModels.effortsKey)
    UserDefaults.standard.set(agent.rawValue, forKey: LeaderModels.agentKey)
  }
}

/// The picker's pills (Figma 167D's pill: a fill block, no stroke): the agent, its model, and its effort where the CLI
/// takes one.
struct TaskAgentPills: View {
  @Bindable var pick: TaskAgentPick
  let agents: [CliAgent]
  var height: CGFloat = 24

  var body: some View {
    HStack(spacing: 6) {
      TaskPill(
        label: pick.agent.map { Text(verbatim: $0.spec.label) } ?? Text("Agent"),
        icon: pick.agent.map { Image(nsImage: PopUpImage.agent($0).image ?? NSImage()) }, height: height
      ) {
        ForEach(agents, id: \.self) { agent in
          Toggle(isOn: Binding(get: { pick.agent == agent }, set: { _ in pick.choose(agent) })) {
            Label {
              Text(verbatim: agent.spec.label)
            } icon: {
              Image(nsImage: PopUpImage.agent(agent).image ?? NSImage())
            }
          }
        }
      }
      .accessibilityLabel(Text("Agent"))
      if let agent = pick.agent, agent.spec.modelFlag != nil {
        let listed = pick.listed[agent] ?? []
        let shown = pick.shownModel
        TaskPill(
          label: Text(verbatim: listed.first { $0.value == shown }?.label ?? String(ui: "默认")), height: height
        ) {
          Toggle(isOn: Binding(get: { shown == nil }, set: { _ in pick.model = nil })) { Text("默认") }
          ForEach(listed, id: \.value) { option in
            Toggle(isOn: Binding(get: { shown == option.value }, set: { _ in pick.model = option.value })) {
              Text(verbatim: option.label)
            }
          }
        }
        .accessibilityLabel(Text("模型"))
      }
      if let agent = pick.agent, !LeaderPicks.efforts(agent).isEmpty {
        let used = pick.options.effort
        TaskPill(
          label: used.map { Text(Self.effortTitle($0)) } ?? Text("默认"), icon: Image(systemName: "gauge.with.needle"),
          height: height
        ) {
          Toggle(isOn: Binding(get: { used == nil }, set: { _ in pick.effort = nil })) { Text("默认") }
          ForEach(LeaderPicks.efforts(agent), id: \.self) { value in
            Toggle(isOn: Binding(get: { used == value }, set: { _ in pick.effort = value })) {
              Text(Self.effortTitle(value))
            }
          }
        }
        .accessibilityLabel(Text("推理强度"))
      }
    }
  }

  /// A level's words (LeaderPickers.tsx `effortText`): Pi's `off` is 关.
  static func effortTitle(_ value: String) -> LocalizedStringResource {
    value == "off" ? "关" : Effort.title(value)
  }
}

/// A card's files (Figma 146F / 146G): a picture is a 64 pt thumbnail, any other file a chip with its name; `remove`
/// draws the ×.
struct TaskAttachmentRow: View {
  let paths: [String]
  var remove: ((String) -> Void)?

  private static let images: Set<String> = ["png", "jpg", "jpeg", "gif", "webp"]

  var body: some View {
    HStack(alignment: .center, spacing: 8) {
      ForEach(paths, id: \.self) { path in
        let name = (path as NSString).lastPathComponent
        if Self.images.contains((path as NSString).pathExtension.lowercased()) {
          Thumbnail(path: path)
            .overlay(alignment: .topTrailing) { removeButton(path, name: name).offset(x: 4, y: -4) }
            .help(Text(verbatim: name))
            .onTapGesture { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
        } else {
          HStack(spacing: 4) {
            Image(systemName: "doc").foregroundStyle(.secondary)
            Text(verbatim: name).lineLimit(1).truncationMode(.middle)
            removeButton(path, name: name)
          }
          .font(.system(size: 12))
          .padding(.horizontal, 6)
          .frame(height: 22)
          .background(Color(nsColor: .quaternarySystemFill), in: .rect(cornerRadius: 6))
          .onTapGesture { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
        }
      }
    }
  }

  @ViewBuilder
  private func removeButton(_ path: String, name: String) -> some View {
    if let remove {
      Button {
        remove(path)
      } label: {
        Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
          .frame(width: 14, height: 14)
      }
      .buttonStyle(.stateIcon)
      .accessibilityLabel(Text("移除 \(name)"))
    }
  }

  /// 64 pt, radius 8; the picture once it is read, a picture glyph meanwhile or when it cannot be read.
  private struct Thumbnail: View {
    let path: String
    @State private var image: NSImage?

    var body: some View {
      ZStack {
        RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .quaternarySystemFill))
        if let image {
          Image(nsImage: image).resizable().scaledToFill()
        } else {
          Image(systemName: "photo").font(.system(size: 18)).foregroundStyle(.tertiary)
        }
      }
      .frame(width: 64, height: 64)
      .clipShape(.rect(cornerRadius: 8))
      .task(id: path) {
        let path = path
        image = await Task.detached { NSImage(contentsOfFile: path) }.value
      }
    }
  }
}

/// The box's text: the GUI composer's text view, ⏎ pastes, ⇧⏎ a new line, Esc drops the box.
struct TaskComposeField: NSViewRepresentable {
  @Binding var text: String
  let placeholder: String
  let send: () -> Void
  let cancel: () -> Void
  /// Files pasted or dropped into the text (the composer's paste: Finder files, a picture as data).
  var attach: ([AttachmentState]) -> Void = { _ in }
  /// The text view's identifier, for the checks.
  let identifier: String
  /// ⌘⏎ (the menu bar panel: save, then hand the card to an agent); nil: ⌘⏎ is ⏎.
  var commandSend: (() -> Void)?

  func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = FocusingScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.borderType = .noBorder
    let view = ComposerTextView()
    view.identifier = NSUserInterfaceItemIdentifier(identifier)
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
    ComposerActions(
      send: { [send, commandSend] in
        if let commandSend, Self.commandHeld { commandSend() } else { send() }
      }, busy: { true }, stop: cancel, attach: attach)
  }

  /// The ⏎ being handled was typed with ⌘ (the composer's text view sends on ⏎ and ⌘⏎ alike).
  @MainActor
  private static var commandHeld: Bool {
    guard let event = NSApp.currentEvent, event.type == .keyDown else { return false }
    return event.modifierFlags.contains(.command)
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let view = scroll.documentView as? ComposerTextView else { return }
    context.coordinator.text = $text
    view.actions = actions
    view.placeholder = placeholder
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

/// What a card's detail shows of its session beyond the card (Figma 146G's status line and 派发): the model it runs,
/// its branch, and the session that pasted the card.
struct TaskDetailInfo {
  var model: String?
  var branch: String?
  var dispatcher: String?
}

/// A card's detail (Detail.tsx, Figma 114B / 146G): its state, title and body edited in place, project › parent, the
/// session's model and branch, its files, its children, the card's recent events, who pasted it; 停止 and 进入会话 (or
/// 派给主理人… for a card that waits), 取消任务 / 恢复任务 and 删除.
struct TaskDetail: View {
  let model: TaskBoardModel
  let cardId: String
  let cards: [TaskCardState]
  let editsTitle: Bool
  var info = TaskDetailInfo()
  let enterSession: (String) -> Void
  let stopSession: (String) -> Void
  /// 派给主理人…, for a card that waits; nil otherwise.
  var redispatch: (() -> Void)?

  @State private var title = ""
  @State private var notes = ""
  @FocusState private var titleFocused: Bool

  static let recent = 3
  private var card: TaskCardState? { cards.first { $0.id == cardId } }

  var body: some View {
    if let card {
      VStack(alignment: .leading, spacing: 12) {
        header(card)
        statusLine(card)
        TextField(text: $notes, prompt: Text("说明"), axis: .vertical) {
          Text("说明")
        }
        .textFieldStyle(.plain)
        .font(.system(size: 13))
        .lineLimit(1...10)
        if let files = card.task.attachments, !files.isEmpty {
          TaskAttachmentRow(paths: files)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("附件"))
        }
        let children = cards.filter { $0.task.parentId == cardId }
        if !children.isEmpty {
          section(Text("子任务 \(children.count)")) {
            ForEach(children) { child in subtaskRow(child) }
          }
        }
        let events = model.events.filter { $0.seq == card.task.seq && $0.kind != .split }.prefix(Self.recent)
        let said = card.task.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !events.isEmpty || !said.isEmpty {
          section(Text("最近活动")) {
            ForEach(Array(events), id: \.id) { event in
              HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: TaskActivityPane.clock(event.at))
                  .font(.system(size: 11).monospacedDigit()).foregroundStyle(.tertiary)
                Text(verbatim: Self.word(event))
              }
              .accessibilityElement(children: .combine)
            }
            if !said.isEmpty {
              Text(verbatim: said).foregroundStyle(.secondary).lineLimit(4)
            }
          }
        }
        HStack(spacing: 12) {
          Text("派发").foregroundStyle(.secondary)
          if card.task.createdBy == "user" || info.dispatcher == nil {
            Text("你贴的")
          } else {
            Text("由 \(info.dispatcher ?? "") 贴出")
          }
        }
        .font(.system(size: 12))
        footer(card)
      }
      .padding(16)
      .frame(width: 640)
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

  private func header(_ card: TaskCardState) -> some View {
    HStack(spacing: 6) {
      StatusGlyph(status: card.state.glyph)
      Text(verbatim: "#\(Int(card.task.seq))").monospacedDigit().foregroundStyle(.secondary).fixedSize()
      TextField(text: $title, prompt: Text("任务标题")) {
        Text("标题")
      }
      .textFieldStyle(.plain)
      .font(.system(size: 14, weight: .semibold))
      .focused($titleFocused)
      .onSubmit(save)
      .frame(minWidth: 120, idealWidth: titleWidth(card.task.title))
      .fixedSize(horizontal: true, vertical: false)
      if let place = placeLine(card) {
        Text(verbatim: place).font(.system(size: 12)).foregroundStyle(.tertiary).lineLimit(1)
          .truncationMode(.middle)
      }
      Spacer(minLength: 8)
      HStack(spacing: 6) {
        if let redispatch {
          Button("派给主理人…", action: redispatch)
        }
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
      .fixedSize()
    }
    .font(.system(size: 13))
    .controlSize(.small)
  }

  /// 「运行中 · 3 分钟  ✳ Opus 5.5  jacoy/refresh-tests」.
  private func statusLine(_ card: TaskCardState) -> some View {
    HStack(spacing: 6) {
      Text(verbatim: card.state.word)
      if let since = card.session?.since {
        Text(verbatim: "·")
        ElapsedText(since: since)
      }
      if let agent = card.session?.agent {
        AgentMark(agent: agent, size: 12)
      }
      if let model = info.model { Text(verbatim: model) }
      if let branch = info.branch { Text(verbatim: branch).foregroundStyle(.tertiary).lineLimit(1) }
    }
    .font(.system(size: 12))
    .foregroundStyle(.secondary)
  }

  private func subtaskRow(_ child: TaskCardState) -> some View {
    HStack(spacing: 6) {
      StatusGlyph(status: child.state.glyph)
      Text(verbatim: "#\(Int(child.task.seq))").monospacedDigit().foregroundStyle(.tertiary)
      Text(verbatim: child.task.title).lineLimit(1)
      if let action = child.session?.action {
        Text(verbatim: action).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer()
      if let agent = child.session?.agent { AgentMark(agent: agent, size: 12) }
      if let since = child.session?.since {
        ElapsedText(since: since).foregroundStyle(.tertiary)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityValue(Text(verbatim: child.state.word))
  }

  private func section<Content: View>(_ heading: Text, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      heading.foregroundStyle(.secondary)
      content()
    }
    .font(.system(size: 12))
  }

  private func footer(_ card: TaskCardState) -> some View {
    HStack {
      let canceled = card.task.manual == .canceled
      Button {
        Task { await model.setManual([cardId], canceled ? .todo : .canceled) }
      } label: {
        canceled ? Text("恢复任务") : Text("取消任务")
      }
      Spacer()
      Button("删除", role: .destructive) {
        model.detail = nil
        Task { await model.remove([cardId]) }
      }
    }
    .buttonStyle(.stateQuiet)
    .font(.system(size: 12))
    .foregroundStyle(.secondary)
  }

  /// The title field as wide as its text, up to half the detail.
  private func titleWidth(_ text: String) -> CGFloat {
    let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold)]).width
    return min(320, ceil(width) + 8)
  }

  /// 「acme-web › 登录改成 Cookie 会话」: the project, and the parent card's title for a sub-card.
  private func placeLine(_ card: TaskCardState) -> String? {
    let project = model.projects.first { $0.id == card.task.projectId }?.name
    let parent = card.task.parentId.flatMap { id in cards.first { $0.id == id }?.task.title }
    let parts = [project, parent].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " › ")
  }

  /// One recent event of this card, without its number and title (146G: 开始 · 已派发 · 贴出).
  static func word(_ e: TaskActivity.Event) -> String {
    switch e.kind {
    case .added: String(ui: "贴出")
    case .started: String(ui: "开始")
    case .dispatched: String(ui: "已派发")
    case .done: String(ui: "完成")
    case .attention: String(ui: "等你处理")
    case .error: String(ui: "出错")
    case .canceled: String(ui: "已取消")
    case .split: ""
    case .notDispatched: String(ui: "没有派发：\((e.reason ?? .failed).reason(AppLang.lang))")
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

/// 交给 agent… and 派给主理人… (Redispatch.tsx, PRD v1.371): which CLI takes this card, with its model and effort; ⏎
/// confirms (the board takes ⏎ when the popover does not have the keyboard: `TaskBoardModel.confirmPick`). The picks
/// are remembered per agent for the next card.
struct TaskAgentPicker: View {
  let title: Text
  let action: Text
  @Bindable var choice: TaskAgentPick
  let agents: [CliAgent]
  var models: (CliAgent) async -> [GuiConfigValue] = { _ in [] }
  let pick: (CliAgent, LeaderOptions) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      title.font(.system(size: 13, weight: .semibold))
      if agents.isEmpty {
        Text("没找到装了的 CLI").foregroundStyle(.secondary)
      } else {
        TaskAgentPills(pick: choice, agents: agents)
        Button {
          guard let agent = choice.agent else { return }
          choice.remember()
          pick(agent, choice.options)
        } label: {
          action
        }
        .buttonStyle(TaskFillButtonStyle(prominent: true))
        .keyboardShortcut(.defaultAction)
      }
    }
    .padding(16)
    .frame(minWidth: 260, alignment: .leading)
    .onAppear { choice.start(agents) }
    .task(id: choice.agent) {
      if let agent = choice.agent { await choice.load(agent, models: models) }
    }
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
