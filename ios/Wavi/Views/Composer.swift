// The input under a conversation (PRD F22 v1.372, Figma Composer `2627:249`, C1–C4): at rest a glass ＋ beside a glass
// field — its placeholder, and at the right end the stop button while the agent runs, else the context ring. Typing (or
// photos) opens it into one glass panel: the photos, the text, and a row with ＋, the session's model · effort · mode
// (each a menu that changes this session only, Figma C13), the ring and send. ＋ takes photos from the camera or the library and files from the
// Files app (up to six in all, Attachments.swift), or opens / 命令 (Figma C4), whose pick goes into the field. Without a
// link it is off and says why. A failed send comes back into the field under a notice.
import SwiftUI

struct Composer: View {
  let remote: RemoteSession
  /// A terminal's page: whether its key row is open (Figma T1–T3), switched by a button in the field.
  var keys: Binding<Bool>?
  @Environment(AppModel.self) private var model
  @FocusState private var focused: Bool
  @State private var text = ""
  private var isTerminal: Bool { remote.terminal == true }
  @State private var photos: [Attachment] = []
  @State private var picking = false
  @State private var shooting = false
  @State private var importing = false
  @State private var commandsOpen = false
  @State private var sending = false
  @State private var error: String?
  /// Figma 98′: where the text's first line starts on screen, for a message just sent to fly from; 「回复」 waits
  /// while it flies.
  @State private var firstLine: CGPoint?
  @State private var holding = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// The + and the round button; one line of text is as tall, so the three share a centre line (and grow with the text).
  @ScaledMetric(relativeTo: .body) private var control: CGFloat = 44

  private var session: String { remote.id }
  private var running: Bool { remote.status == .running }
  private var limits: Shared.Limits { Shared.data.limits }
  /// Open into the panel: something typed or picked, or the field has the keyboard.
  private var expanded: Bool { focused || !text.isEmpty || !photos.isEmpty }
  private var canSend: Bool { (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !photos.isEmpty) && !sending && model.isOpen }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let error { Notice(tone: .danger, message: error) }
      if keys?.wrappedValue == true, !focused { TerminalKeys(session: session) }
      if expanded { panel } else { resting }
      // Right over the keyboard while typing.
      if isTerminal, focused { TerminalKeys(session: session) }
    }
    .animation(.snappy(duration: 0.25), value: expanded)
    .padding(.horizontal, Metric.margin)
    .padding(.bottom, 4)
    .attachmentSources($photos, shooting: $shooting, picking: $picking, importing: $importing, error: $error)
    .sheet(isPresented: $commandsOpen) {
      CommandsSheet(session: session) { command in
        text = "/\(command.name) "
        focused = true
      }
    }
    // 「放进 /compact」 in the context sheet: into the field, not sent.
    .onChange(of: model.pendingInsert[session]) { _, command in
      guard let command else { return }
      text = inserting(command, into: text)
      model.insertTaken(session)
    }
  }

  /// At rest: ＋ in its own glass circle, the field beside it with stop or the ring at its end.
  private var resting: some View {
    HStack(alignment: .bottom, spacing: 8) {
      attach.glass(control / 2, interactive: true)
      HStack(spacing: 4) {
        field
        keysButton
        if running && model.isOpen { stopButton } else if let context = remote.context { ContextRing(session: session, context: context) }
      }
      .padding(.trailing, 6)
      .glass(control / 2)
    }
  }

  /// Typing: one panel — the photos, the text, then ＋ · the settings · the ring · send.
  private var panel: some View {
    VStack(alignment: .leading, spacing: 4) {
      if !photos.isEmpty { AttachmentStrip(items: $photos).padding(.top, 8) }
      field
      HStack(spacing: 4) {
        attach
        if let settings = remote.settings, !settings.items.isEmpty { settingMenus(settings) }
        Spacer(minLength: 0)
        if let context = remote.context { ContextRing(session: session, context: context) }
        if running && model.isOpen && !canSend { stopButton } else { sendButton }
      }
      .padding(.trailing, 6)
      .padding(.bottom, 6)
    }
    .glass(Metric.radiusField + 4)
  }

  private var field: some View {
    TextField(placeholder, text: $text, axis: .vertical)
      .font(.ui(.body))
      .lineLimit(1...6)
      .focused($focused)
      .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { firstLine = $0 }
      .foregroundStyle(Color.textPrimary)
      .padding(.horizontal, 16)
      .padding(.vertical, 8)
      .frame(minHeight: control)
      .disabled(!model.isOpen)
  }

  private var placeholder: String {
    if !model.isOpen { return String(localized: "连上 Mac 后才能发送") }
    if holding { return "" }
    return running ? String(localized: "补一句…") : String(localized: "回复")
  }

  @ViewBuilder private var keysButton: some View {
    if let keys {
      Button { withAnimation(.snappy(duration: 0.25)) { keys.wrappedValue.toggle() } } label: {
        Icon(keys.wrappedValue ? "keyboard.fill" : "keyboard", size: 20).foregroundStyle(Color.textPrimary)
          .frame(width: control, height: control).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!model.isOpen)
      .accessibilityLabel("按键")
      .accessibilityValue(keys.wrappedValue ? String(localized: "已展开") : String(localized: "已收起"))
    }
  }

  private var attach: some View {
    Menu {
      Section {
        Button { shooting = true } label: { Label("拍照", systemImage: "camera") }
        Button { picking = true } label: { Label("照片", systemImage: "photo") }
        Button { importing = true } label: { Label("文件", systemImage: "doc") }
      }
      .disabled(photos.count >= limits.photos)
      // A terminal's agent lists none here: its own menu opens when / is typed.
      if !isTerminal { Button { commandsOpen = true } label: { Label("/ 命令", systemImage: "text.bubble") } }
    } label: {
      Icon("plus", size: 20).foregroundStyle(Color.textPrimary).frame(width: control, height: control)
    }
    .disabled(!model.isOpen)
    .opacity(model.isOpen ? 1 : 0.4)
    .accessibilityLabel("添加")
  }

  /// The session's model · effort · mode (Figma C3): the agent's mark before the model, a symbol before the others. Each
  /// opens its own menu (C13) and changes this session only, never the agent's defaults. A terminal session mid-turn is
  /// locked until the turn ends; an agent whose terminal cannot change them for one session only shows them.
  private func settingMenus(_ settings: SessionSettings) -> some View {
    HStack(spacing: 12) {
      ForEach(settings.items, id: \.kind) { item in settingMenu(item, settings) }
    }
    .font(.ui(.subheadline))
    .lineLimit(1)
    .frame(minHeight: control)
  }

  private func settingMenu(_ item: SessionSettings.Item, _ settings: SessionSettings) -> some View {
    let editable = settings.locked == nil && settings.readOnly != true
    return Menu {
      Section(item.kind == "model" ? Shared.agent(remote.agent).name : settingKindLabel(item.kind)) {
        Picker(settingKindLabel(item.kind), selection: Binding(get: { item.current }, set: { pick(item, $0) })) {
          ForEach(item.values, id: \.value) { value in
            if item.kind == "permission" && unaskedLevels.contains(value.value) {
              Label(value.label, systemImage: "exclamationmark.triangle").tag(value.value)
            } else {
              Text(value.label).tag(value.value)
            }
          }
        }
        .disabled(!editable)
      }
      if let note = settingsNote(settings) { Section { Text(note) } }
    } label: {
      HStack(spacing: 4) {
        switch item.kind {
        case "model": AgentMark(agent: remote.agent, size: 16)
        case "effort": Image(systemName: "gauge.with.needle").foregroundStyle(Color.textSecondary)
        default: Image(systemName: "checkmark.shield").foregroundStyle(Color.textSecondary)
        }
        Text(item.currentLabel).fontWeight(item.kind == "model" ? .semibold : .regular).foregroundStyle(Color.textPrimary)
      }
      .opacity(editable ? 1 : 0.4)
      .contentShape(Rectangle())
    }
    .accessibilityLabel(settingKindLabel(item.kind))
    .accessibilityValue(item.currentLabel)
  }

  /// The menu's last line: why nothing can be picked, or that a pick waits for the running turn.
  private func settingsNote(_ settings: SessionSettings) -> String? {
    if settings.locked != nil { return String(localized: "这一轮结束后可以改") }
    if settings.readOnly == true { return String(localized: "终端里的 \(Shared.agent(remote.agent).name) 不能只改这个会话") }
    return running ? String(localized: "这一轮结束后生效") : nil
  }

  private func pick(_ item: SessionSettings.Item, _ value: String) {
    guard value != item.current else { return }
    Task {
      let result = await model.call(.setSetting(session: session, kind: item.kind, value: value))
      error = result.error.map { String(localized: "没有改成：\($0)") }
    }
  }

  private var sendButton: some View {
    Button(action: send) {
      Icon("arrow.up", size: 18, weight: .semibold)
        .foregroundStyle(Color.solidOn)
        .frame(width: 32, height: 32)
        .background(canSend ? Color.solidFill : Color.fillStrong, in: Circle())
    }
    .buttonStyle(.plain)
    .disabled(!canSend)
    .frame(width: control, height: control)
    .accessibilityLabel("发送")
  }

  /// Stop (Esc) while the agent runs: the text colour's disc with a square.
  private var stopButton: some View {
    Button(action: stop) {
      Image(systemName: "stop.fill").font(.system(size: 12))
        .foregroundStyle(Color.bgApp)
        .frame(width: 32, height: 32)
        .background(Color.textPrimary, in: Circle())
    }
    .buttonStyle(.plain)
    .frame(width: control, height: control)
    .accessibilityLabel("停止")
  }

  private func send() {
    guard canSend else { return }
    sending = true
    error = nil
    // On screen and out of the field at once; the Mac may take a while (it starts an agent that has not started).
    let (sentText, sentPhotos) = (text, photos)
    // A picture counts as one; a file (no picture of it) is listed by its name.
    // A terminal shows what was typed itself.
    let pending = isTerminal ? "" : model.willSend(session, text: sentText, photos: sentPhotos.filter { $0.image != nil }.count,
      files: sentPhotos.filter { $0.image == nil }.map(\.photo.name), from: sentText.isEmpty ? nil : firstLine)
    text = ""
    photos = []
    if !reduceMotion, !isTerminal {
      holding = true
      Task {
        try? await Task.sleep(for: .milliseconds(380))
        holding = false
      }
    }
    Task {
      let result = await model.call(.send(session: session, text: sentText, photos: sentPhotos.map(\.photo)))
      sending = false
      if result.error == nil { model.sent(session, id: pending) }
      if let failure = result.error {
        model.failedToSend(session, id: pending)
        error = String(localized: "没有发出去：\(failure)")
        // Back where it was, to send again.
        if text.isEmpty { text = sentText }
        if photos.isEmpty { photos = sentPhotos }
      }
    }
  }

  private func stop() {
    Task { if let failure = await model.call(.interrupt(session: session)).error { error = failure } }
  }
}

/// Permission levels that run tools without asking: marked in the 模式 menu with a shape, not colour alone.
private let unaskedLevels: Set<String> = ["auto", "full-access", "danger-full-access", "always-approve"]

private func settingKindLabel(_ kind: String) -> String {
  switch kind {
  case "model": String(localized: "模型")
  case "effort": String(localized: "思考程度")
  default: String(localized: "模式")
  }
}
