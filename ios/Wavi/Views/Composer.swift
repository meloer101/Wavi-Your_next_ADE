// The input under a conversation (PRD F22 v1.354, Figma Composer `2627:249`, C1–C4): at rest a glass ＋ beside a glass
// field — its placeholder, and at the right end the stop button while the agent runs, else the context ring. Typing (or
// photos) opens it into one glass panel: the photos, the text, and a row with ＋, the session's model · effort · mode
// (opening the settings sheet), the ring and send. ＋ takes photos from the camera or the library (up to six). Without a
// link it is off and says why. A failed send comes back into the field under a notice. Photos are drawn again as JPEG on
// the phone before they go: that drops their EXIF, location included.
import PhotosUI
import SwiftUI

struct Composer: View {
  let remote: RemoteSession
  @Environment(AppModel.self) private var model
  @FocusState private var focused: Bool
  @State private var settingsOpen = false
  @State private var text = ""
  @State private var photos: [Picked] = []
  @State private var picking = false
  @State private var picked: [PhotosPickerItem] = []
  @State private var shooting = false
  @State private var sending = false
  @State private var error: String?
  /// Figma 98′: where the text's first line starts on screen, for a message just sent to fly from; 「回复」 waits
  /// while it flies.
  @State private var firstLine: CGPoint?
  @State private var holding = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// The + and the round button; one line of text is as tall, so the three share a centre line (and grow with the text).
  @ScaledMetric(relativeTo: .body) private var control: CGFloat = 44

  private struct Picked: Identifiable {
    let id = UUID()
    let image: UIImage
    let photo: RemotePhoto
  }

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
    .photosPicker(isPresented: $picking, selection: $picked, maxSelectionCount: max(1, limits.photos - photos.count), matching: .images)
    // 「放进 /compact」 in the context sheet: into the field, not sent.
    .onChange(of: model.pendingInsert[session]) { _, command in
      guard let command else { return }
      text = inserting(command, into: text)
      model.insertTaken(session)
    }
    .onChange(of: picked) { _, items in
      guard !items.isEmpty else { return }
      picked = []
      Task { await add(items) }
    }
    .fullScreenCover(isPresented: $shooting) {
      Camera { image in Task { await addImages([image]) } }.ignoresSafeArea()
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
      if !photos.isEmpty { strip.padding(.top, 8) }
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
      Button { shooting = true } label: { Label("拍照", systemImage: "camera") }
      Button { picking = true } label: { Label("照片", systemImage: "photo") }
    } label: {
      Icon("plus", size: 20).foregroundStyle(Color.textPrimary).frame(width: control, height: control)
    }
    .disabled(photos.count >= limits.photos || !model.isOpen)
    .opacity(model.isOpen ? 1 : 0.4)
    .accessibilityLabel("加照片")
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

  private var strip: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(photos) { p in
          Image(uiImage: p.image).resizable().scaledToFill().frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: Metric.radiusControl))
            .overlay(alignment: .topTrailing) {
              Button { photos.removeAll { $0.id == p.id } } label: {
                Icon("xmark", size: 12).foregroundStyle(Color.textPrimary).frame(width: 22, height: 22).background(Color.bgSheet, in: Circle())
              }
              .padding(4)
              .accessibilityLabel("移除照片")
            }
        }
      }
      .padding(.horizontal, 4)
    }
  }

  private func add(_ items: [PhotosPickerItem]) async {
    var images: [UIImage] = []
    for item in items {
      if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) { images.append(image) }
    }
    await addImages(images)
  }

  /// Long edge 2048 px, JPEG: plenty for an agent to read a screenshot, a few MB for six, and no EXIF.
  private func addImages(_ images: [UIImage]) async {
    var tooBig = false
    for image in images where photos.count < limits.photos {
      let scale = min(1, 2048 / max(image.size.width * image.scale, image.size.height * image.scale))
      let size = CGSize(width: (image.size.width * image.scale * scale).rounded(), height: (image.size.height * image.scale * scale).rounded())
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      let redrawn = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
      guard let jpeg = redrawn.jpegData(compressionQuality: 0.85) else { continue }
      if jpeg.count > limits.photoBytes {
        tooBig = true
        continue
      }
      photos.append(Picked(image: redrawn, photo: RemotePhoto(name: "photo-\(Int(Date().timeIntervalSince1970 * 1000))-\(photos.count).jpg", data: jpeg.base64EncodedString())))
    }
    error = tooBig ? String(localized: "有一张照片超过 10 MB，没有加上") : nil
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

/// The system camera, one photo.
private struct Camera: UIViewControllerRepresentable {
  let onPhoto: (UIImage) -> Void
  @Environment(\.dismiss) private var dismiss

  func makeUIViewController(context: Context) -> UIImagePickerController {
    let picker = UIImagePickerController()
    picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
    picker.delegate = context.coordinator
    return picker
  }

  func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    let parent: Camera
    init(_ parent: Camera) { self.parent = parent }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
      if let image = info[.originalImage] as? UIImage { parent.onPhoto(image) }
      parent.dismiss()
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
  }
}
