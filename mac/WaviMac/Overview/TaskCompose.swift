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
  /// The agents that could lead a card but are not installed (没装, greyed).
  var missing: [CliAgent] = []
  /// An agent's models as its CLI lists them (asked once per box), for the model column.
  var models: (CliAgent) async -> [GuiConfigValue] = { _ in [] }
  /// The card was made: the board takes the keyboard back and starts its leader with the model and effort picked, if
  /// one was chosen.
  let onPasted: (TaskCard, CliAgent?, LeaderOptions) -> Void

  @State private var text = ""
  @State private var project: String = ""
  @State private var leader: String = UserDefaults.standard.string(forKey: Self.leaderKey) ?? Self.none
  @State private var busy = false
  /// Files to copy for the card (v1.275), at most `TaskLimits.attachments`.
  @State private var attachments: [String] = []
  @State private var probed: [CliAgent: [GuiConfigValue]] = [:]
  @State private var picks = LeaderModels.saved()
  @State private var efforts = LeaderModels.saved(LeaderModels.effortsKey)

  static let width: CGFloat = 460
  static let leaderKey = "taskBoard.leader"
  static let projectKey = "taskBoard.project"
  static let none = "none"

  private var child: Bool { state.parentId != nil }
  private var chosen: CliAgent? { leaders.first { $0.rawValue == leader } }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if !attachments.isEmpty {
        TaskAttachmentRow(paths: attachments) { path in attachments.removeAll { $0 == path } }
      }
      TaskComposeField(
        text: $text, placeholder: String(ui: "任务标题"), send: paste, cancel: cancel,
        attach: { add($0.map(\.path)) }
      )
      .frame(height: 76)
      HStack(spacing: 8) {
        Button(action: pick) {
          Image(systemName: "plus").frame(width: 16, height: 16)
        }
        .buttonStyle(.stateIcon)
        .disabled(attachments.count >= TaskLimits.attachments)
        .help(Text("添加附件"))
        .accessibilityLabel(Text("添加附件"))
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
          leaderMenu
          if let agent = chosen, !LeaderPicks.efforts(agent).isEmpty { effortMenu(agent) }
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
    .task {
      for agent in leaders where agent.spec.modelFlag != nil {
        probed[agent] = LeaderPicks.models(agent, probed: await models(agent))
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text("贴一张"))
  }

  /// The leader button (Figma 146F): the agent's mark and its model (or the agent's name on 默认), else 暂不派发; its
  /// menu lists each installed agent with its models in a submenu (「<Agent> 的模型」: 默认, then the CLI's), 暂不派发,
  /// then the agents not installed, greyed.
  private var leaderMenu: some View {
    Menu {
      ForEach(leaders, id: \.self) { agent in
        let listed = probed[agent] ?? []
        let used = LeaderPicks.usedPick(picks[agent.rawValue], offered: listed.map(\.value))
        Menu {
          Section(String(ui: "\(agent.spec.label) 的模型")) {
            Toggle(isOn: Binding(get: { chosen == agent && used == nil }, set: { _ in choose(agent, model: nil) })) {
              Text("默认")
            }
            ForEach(listed, id: \.value) { option in
              Toggle(
                isOn: Binding(
                  get: { chosen == agent && used == option.value }, set: { _ in choose(agent, model: option.value) })
              ) {
                Text(verbatim: option.label)
              }
            }
          }
        } label: {
          Label {
            Text(verbatim: agent.spec.label)
          } icon: {
            Image(nsImage: PopUpImage.agent(agent).image ?? NSImage())
          }
        } primaryAction: {
          choose(agent, model: used)
        }
      }
      Divider()
      Button("暂不派发") { leader = Self.none }
      if !missing.isEmpty {
        Section("没装") {
          ForEach(missing, id: \.self) { agent in
            Button {
            } label: {
              Label {
                Text(verbatim: agent.spec.label)
              } icon: {
                Image(nsImage: PopUpImage.agent(agent).image ?? NSImage())
              }
            }
            .disabled(true)
          }
        }
      }
    } label: {
      if let agent = chosen {
        Label {
          Text(verbatim: leaderLabel(agent))
        } icon: {
          Image(nsImage: PopUpImage.agent(agent).image ?? NSImage())
        }
      } else {
        Text("暂不派发")
      }
    }
    .menuStyle(.button)
    .buttonStyle(.stateText)
    .fixedSize()
    .accessibilityLabel(Text("主理人"))
  }

  /// The effort button (Figma 146F: the gauge and 高, no arrows), shown while the leader's CLI takes an effort; its menu
  /// is 默认, then the agent's levels (LeaderPickers.tsx).
  private func effortMenu(_ agent: CliAgent) -> some View {
    let used = LeaderPicks.usedPick(efforts[agent.rawValue], offered: LeaderPicks.efforts(agent))
    return Menu {
      Section(String(ui: "推理强度")) {
        Toggle(isOn: Binding(get: { used == nil }, set: { _ in pickEffort(agent, nil) })) { Text("默认") }
        ForEach(LeaderPicks.efforts(agent), id: \.self) { value in
          Toggle(isOn: Binding(get: { used == value }, set: { _ in pickEffort(agent, value) })) {
            Text(Self.effortTitle(value))
          }
        }
      }
    } label: {
      Label {
        if let used { Text(Self.effortTitle(used)) } else { Text("默认推理强度") }
      } icon: {
        Image(systemName: "gauge.with.needle")
      }
      // 146F: the gauge and the level in secondary text at regular weight, under the leader's model.
      .fontWeight(.regular)
      .foregroundStyle(.secondary)
    }
    .menuStyle(.button)
    .buttonStyle(.stateText)
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel(Text("推理强度"))
  }

  /// A level's words (LeaderPickers.tsx `effortText`): Pi's `off` is 关.
  private static func effortTitle(_ value: String) -> LocalizedStringResource {
    value == "off" ? "关" : Effort.title(value)
  }

  private func pickEffort(_ agent: CliAgent, _ value: String?) {
    efforts[agent.rawValue] = value
    LeaderModels.save(efforts, LeaderModels.effortsKey)
  }

  /// The model's label while one is picked and listed, else the agent's name.
  private func leaderLabel(_ agent: CliAgent) -> String {
    let listed = probed[agent] ?? []
    guard let used = LeaderPicks.usedPick(picks[agent.rawValue], offered: listed.map(\.value)) else {
      return agent.spec.label
    }
    return listed.first { $0.value == used }?.label ?? agent.spec.label
  }

  private func choose(_ agent: CliAgent, model: String?) {
    leader = agent.rawValue
    picks[agent.rawValue] = model
    LeaderModels.save(picks)
  }

  /// + : the system's file panel; several at once.
  private func pick() {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    guard panel.runModal() == .OK else { return }
    add(panel.urls.map(\.path))
  }

  /// New paths, each once, up to the card's limit (Compose.tsx `add`).
  private func add(_ paths: [String]) {
    for path in paths where !attachments.contains(path) && attachments.count < TaskLimits.attachments {
      attachments.append(path)
    }
  }

  /// The box's centre: at the click (its top-left there) or the canvas's middle, kept inside the canvas.
  private var place: CGPoint {
    let size = model.size
    let half = CGSize(width: Self.width / 2, height: attachments.isEmpty ? 64 : 104)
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
    // The box keeps what was typed; the board's problem line says why nothing was pasted.
    guard !projectId.isEmpty else {
      model.problem = String(ui: "先添加一个项目，再贴卡片")
      return
    }
    busy = true
    let draft = TaskDraft(
      projectId: projectId, title: split.title, parentId: state.parentId,
      body: split.body.isEmpty ? nil : split.body, attachments: attachments.isEmpty ? nil : attachments,
      pos: state.pos)
    let agent = child ? nil : chosen
    let picked = LeaderOptions(
      model: agent.flatMap { agent in
        LeaderPicks.usedPick(picks[agent.rawValue], offered: (probed[agent] ?? []).map(\.value))
      },
      effort: agent.flatMap { LeaderPicks.usedPick(efforts[$0.rawValue], offered: LeaderPicks.efforts($0)) })
    Task {
      defer { busy = false }
      guard let made = await model.create(draft) else { return }
      if !child {
        UserDefaults.standard.set(projectId, forKey: Self.projectKey)
        UserDefaults.standard.set(leader, forKey: Self.leaderKey)
      }
      model.selected = [made.id]
      model.compose = nil
      onPasted(made, agent, picked)
    }
  }

  private func cancel() {
    model.compose = nil
    model.problem = nil
  }
}

/// The model (and, under `effortsKey`, the effort) picked per agent for a card's leader, remembered on this Mac
/// (picks.ts `leaderPicks.models` / `.efforts`); absent means 默认.
enum LeaderModels {
  static let key = "taskBoard.leaderModels"
  static let effortsKey = "taskBoard.leaderEfforts"

  static func saved(_ key: String = key) -> [String: String] {
    (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
  }

  static func save(_ picks: [String: String], _ key: String = key) { UserDefaults.standard.set(picks, forKey: key) }
}

/// What a card's leader starts with beyond its agent; nil passes none (默认).
struct LeaderOptions: Equatable {
  var model: String?
  var effort: String?

  /// The model and effort remembered for `agent`, each only while its menu still lists it (LeaderPickers.tsx
  /// `optionsOf`); `models` are the model values the agent's menu lists.
  static func remembered(_ agent: CliAgent, models: [String]) -> LeaderOptions {
    LeaderOptions(
      model: LeaderPicks.usedPick(LeaderModels.saved()[agent.rawValue], offered: models),
      effort: LeaderPicks.usedPick(
        LeaderModels.saved(LeaderModels.effortsKey)[agent.rawValue], offered: LeaderPicks.efforts(agent)))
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
  var identifier = "taskBoard.compose"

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
    ComposerActions(send: send, busy: { true }, stop: cancel, attach: attach)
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
