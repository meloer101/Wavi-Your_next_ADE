// Photos and files sent with a message (PRD F22 v1.354, Figma B5 `2639:1503`, C4 `2641:2073`): the composer's ＋ and
// 新建会话's 第一句话 share them. Photos are drawn again as JPEG on the phone before they go (long edge 2048 px), which
// drops their EXIF, location included; a file goes as it is, under its own name, so the agent sees its type. Up to six
// in all, each at most the Mac's 10 MB.
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// One photo or file waiting to be sent: a photo shows its picture, a file its name.
struct Attachment: Identifiable {
  let id = UUID()
  let image: UIImage?
  let photo: RemotePhoto
}

/// Where photos and files come from: the camera, the library and the Files app, each opened by its flag.
struct AttachmentSources: ViewModifier {
  @Binding var items: [Attachment]
  @Binding var shooting: Bool
  @Binding var picking: Bool
  @Binding var importing: Bool
  @Binding var error: String?
  @State private var picked: [PhotosPickerItem] = []

  private var limits: Shared.Limits { Shared.data.limits }

  func body(content: Content) -> some View {
    content
      .photosPicker(isPresented: $picking, selection: $picked, maxSelectionCount: max(1, limits.photos - items.count), matching: .images)
      .onChange(of: picked) { _, chosen in
        guard !chosen.isEmpty else { return }
        picked = []
        Task { await add(chosen) }
      }
      .fullScreenCover(isPresented: $shooting) {
        Camera { image in addImages([image]) }.ignoresSafeArea()
      }
      .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
        if case .success(let urls) = result { addFiles(urls) }
      }
  }

  private func add(_ chosen: [PhotosPickerItem]) async {
    var images: [UIImage] = []
    for item in chosen {
      if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) { images.append(image) }
    }
    addImages(images)
  }

  /// Long edge 2048 px, JPEG: plenty for an agent to read a screenshot, a few MB for six, and no EXIF.
  private func addImages(_ images: [UIImage]) {
    var tooBig = false
    for image in images where items.count < limits.photos {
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
      let name = "photo-\(Int(Date().timeIntervalSince1970 * 1000))-\(items.count).jpg"
      items.append(Attachment(image: redrawn, photo: RemotePhoto(name: name, data: jpeg.base64EncodedString())))
    }
    if tooBig { error = String(localized: "有一张照片超过 10 MB，没有加上") }
  }

  /// A file from the Files app, read while its access lasts: its size is asked first, so a large video is never read;
  /// one over the limit, a folder or one that cannot be read is left out and said so.
  private func addFiles(_ urls: [URL]) {
    var tooBig = false
    var unreadable = false
    for url in urls where items.count < limits.photos {
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
      guard values?.isRegularFile == true, let size = values?.fileSize else {
        unreadable = true
        continue
      }
      if size == 0 || size > limits.photoBytes {
        tooBig = true
        continue
      }
      guard let data = try? Data(contentsOf: url) else {
        unreadable = true
        continue
      }
      items.append(Attachment(image: nil, photo: RemotePhoto(name: Self.fileName(url.lastPathComponent), data: data.base64EncodedString())))
    }
    if tooBig { error = String(localized: "有一个文件超过 10 MB，没有加上") }
    if unreadable { error = String(localized: "有一个文件读不出来，没有加上") }
  }

  /// The name as the Mac takes it: not hidden, no folder or control characters, at most 120 UTF-16 units with the
  /// extension kept.
  static func fileName(_ raw: String) -> String {
    var name = String(raw.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F && $0 != "/" && $0 != "\\" }.map(Character.init))
    while name.hasPrefix(".") { name.removeFirst() }
    if name.isEmpty { name = "file" }
    guard name.utf16.count > 120 else { return name }
    let ext = (name as NSString).pathExtension
    let tail = ext.isEmpty || ext.utf16.count > 20 ? "" : ".\(ext)"
    var stem = tail.isEmpty ? name : String(name.dropLast(tail.count))
    while stem.utf16.count + tail.utf16.count > 120 { stem.removeLast() }
    return stem + tail
  }
}

extension View {
  func attachmentSources(_ items: Binding<[Attachment]>, shooting: Binding<Bool>, picking: Binding<Bool>, importing: Binding<Bool>, error: Binding<String?>) -> some View {
    modifier(AttachmentSources(items: items, shooting: shooting, picking: picking, importing: importing, error: error))
  }
}

/// The waiting photos and files in a row, each with its ✕.
struct AttachmentStrip: View {
  @Binding var items: [Attachment]

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(items) { item in
          tile(item)
            .frame(width: 72, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: Metric.radiusControl))
            .overlay(alignment: .topTrailing) {
              Button { items.removeAll { $0.id == item.id } } label: {
                Icon("xmark", size: 12).foregroundStyle(Color.textPrimary).frame(width: 22, height: 22).background(Color.bgSheet, in: Circle())
              }
              .padding(4)
              .accessibilityLabel(item.image == nil ? "移除文件" : "移除照片")
            }
        }
      }
      .padding(.horizontal, 4)
    }
  }

  @ViewBuilder private func tile(_ item: Attachment) -> some View {
    if let image = item.image {
      Image(uiImage: image).resizable().scaledToFill()
    } else {
      VStack(spacing: 4) {
        Image(systemName: "doc").font(.system(size: 20)).foregroundStyle(Color.textPrimary)
        Text(item.photo.name).font(.ui(.caption2)).foregroundStyle(Color.textSecondary).lineLimit(2).multilineTextAlignment(.center)
      }
      .padding(6)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.fillStrong)
    }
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

/// / 命令 (Figma C4): the session's commands, then its skills, as its agent reported them; a pick goes into the field.
struct CommandsSheet: View {
  let session: String
  let onPick: (RemoteCommand) -> Void
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var items: [RemoteCommand]?
  @State private var failure: String?
  @State private var query = ""

  init(session: String, items: [RemoteCommand]? = nil, onPick: @escaping (RemoteCommand) -> Void) {
    self.session = session
    self.onPick = onPick
    _items = State(initialValue: items)
  }

  private var shown: [RemoteCommand] {
    let q = query.trimmingCharacters(in: .whitespaces).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard !q.isEmpty else { return items ?? [] }
    let all = items ?? []
    return all.filter { $0.name.lowercased().hasPrefix(q) } + all.filter { !$0.name.lowercased().hasPrefix(q) && $0.name.lowercased().contains(q) }
  }

  var body: some View {
    NavigationStack {
      Group {
        if let failure {
          ContentUnavailableView(failure, systemImage: "exclamationmark.triangle")
        } else if items == nil {
          ProgressView()
        } else if shown.isEmpty {
          ContentUnavailableView(query.isEmpty ? String(localized: "没有 / 命令") : String(localized: "没有匹配的命令"), systemImage: "text.bubble")
        } else {
          List {
            let commands = shown.filter { !$0.skill }
            let skills = shown.filter(\.skill)
            if !commands.isEmpty { Section("命令") { ForEach(commands) { row($0) } } }
            if !skills.isEmpty { Section("Skills") { ForEach(skills) { row($0) } } }
          }
        }
      }
      .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
      .navigationTitle("/ 命令")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
    }
    .task {
      guard items == nil else { return }
      let result = await model.call(.commands(session: session))
      if let list = result.decode(CommandList.self) { items = list.items } else { failure = failureText(result.error, String(localized: "没有读到命令")) }
    }
  }

  private func row(_ command: RemoteCommand) -> some View {
    Button {
      onPick(command)
      dismiss()
    } label: {
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text("/\(command.name)").font(.mono()).foregroundStyle(Color.textPrimary)
          if let hint = command.hint { Text(hint).font(.mono(.footnote)).foregroundStyle(Color.textSecondary) }
        }
        if !command.description.isEmpty {
          Text(command.description).font(.ui(.footnote)).foregroundStyle(Color.textSecondary).lineLimit(2)
        }
      }
    }
  }
}
