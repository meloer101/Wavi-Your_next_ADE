// The input under a conversation (PRD F22 v1.354, Figma Composer `2627:249`, C1–C4): at rest a glass ＋ beside a glass
// field — its placeholder, and at the right end the stop button while the agent runs, else the context ring. Typing (or
// photos) opens it into one glass panel: the photos, the text, and a row with ＋, the session's model · effort · mode
// (opening the settings sheet), the ring and send. ＋ takes photos from the camera or the library and files from the
// Files app (up to six in all, Attachments.swift), or opens / 命令 (Figma C4), whose pick goes into the field. Without a
// link it is off and says why. A failed send comes back into the field under a notice.
import SwiftUI

struct Composer: View {
  let remote: RemoteSession
  @Environment(AppModel.self) private var model
  @FocusState private var focused: Bool
  @State private var settingsOpen = false
  @State private var text = ""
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
      if expanded { panel } else { resting }
    }
    .animation(.snappy(duration: 0.25), value: expanded)
    .sheet(isPresented: $settingsOpen) { SessionSettingsSheet(session: session) }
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
        if let settings = remote.settings, !settings.items.isEmpty { settingsButton(settings) }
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

  private var attach: some View {
    Menu {
      Section {
        Button { shooting = true } label: { Label("拍照", systemImage: "camera") }
        Button { picking = true } label: { Label("照片", systemImage: "photo") }
        Button { importing = true } label: { Label("文件", systemImage: "doc") }
      }
      .disabled(photos.count >= limits.photos)
      Button { commandsOpen = true } label: { Label("/ 命令", systemImage: "text.bubble") }
    } label: {
      Icon("plus", size: 20).foregroundStyle(Color.textPrimary).frame(width: control, height: control)
    }
    .disabled(!model.isOpen)
    .opacity(model.isOpen ? 1 : 0.4)
    .accessibilityLabel("添加")
  }

  /// The session's model · effort · mode (Figma C3): the agent's mark before the model, a symbol before the others.
  private func settingsButton(_ settings: SessionSettings) -> some View {
    Button { settingsOpen = true } label: {
      HStack(spacing: 12) {
        ForEach(Array(settings.items.enumerated()), id: \.offset) { _, item in
          HStack(spacing: 4) {
            switch item.kind {
            case "model": AgentMark(agent: remote.agent, size: 16)
            case "effort": Image(systemName: "gauge.with.needle").foregroundStyle(Color.textSecondary)
            default: Image(systemName: "checkmark.shield").foregroundStyle(Color.textSecondary)
            }
            Text(item.currentLabel).fontWeight(item.kind == "model" ? .semibold : .regular).foregroundStyle(Color.textPrimary)
          }
        }
      }
      .font(.ui(.subheadline))
      .lineLimit(1)
      .frame(minHeight: control)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .opacity(settings.locked != nil ? 0.4 : 1)
    .accessibilityLabel("会话设置")
    .accessibilityValue(settings.items.map(\.currentLabel).joined(separator: String(localized: "，", comment: "Between the items of a list")))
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
    let pending = model.willSend(session, text: sentText, photos: sentPhotos.count, from: sentText.isEmpty ? nil : firstLine)
    text = ""
    photos = []
    if !reduceMotion {
      holding = true
      Task {
        try? await Task.sleep(for: .milliseconds(380))
        holding = false
      }
    }
    Task {
      let result = await model.call(.send(session: session, text: sentText, photos: sentPhotos.map(\.photo)))
      sending = false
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
