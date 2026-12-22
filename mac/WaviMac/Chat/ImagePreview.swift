// The image preview (src/renderer/gui/ImagePreview.tsx, image-zoom.ts; PRD F23 v1.246, Figma 147E): a picture of the
// session over the chat, every picture of the session one ‹ › away. Its bar: the name and N / M, − ratio + 适应窗口
// (greyed while fitted), 在 Finder 中显示, 复制图片 (已复制 for a moment), ×. Fitted at first (never above 100 %); ⌘+ /
// ⌘− zoom around the centre, ⌘ or ⌃ with the wheel and pinching around the pointer, the plain wheel and dragging move
// a picture larger than the stage, a double click goes between fitted and 100 %, a click beside the picture closes,
// ← → step, Esc closes; a GIF plays. The view math is WaviKit's ImageZoom.
import AppKit
import ImageIO
import SwiftUI
import WaviKit

/// The session's pictures, decoded off the main thread once and kept by path: a thumbnail at its drawn size, the
/// preview at full size. The transcript redraws on every streamed piece; reading a picture from disk there would block
/// it each time.
@MainActor
enum ChatImages {
  private static let cache = NSCache<NSString, NSImage>()

  private struct Decoded: @unchecked Sendable { let image: NSImage? }

  private static func key(_ path: String, _ points: CGFloat?) -> NSString {
    "\(path)#\(points.map { "\(Int($0))" } ?? "full")" as NSString
  }

  /// Already decoded: nil until `load` has run for it.
  static func cached(_ path: String, points: CGFloat? = nil) -> NSImage? { cache.object(forKey: key(path, points)) }

  /// The picture at `points` (both sides at most, at 2× for Retina), or whole for nil; nil when it is no picture.
  static func load(_ path: String, points: CGFloat? = nil) async -> NSImage? {
    if let image = cached(path, points: points) { return image }
    let file = (path as NSString).expandingTildeInPath
    let decoded = await Task.detached(priority: .userInitiated) { () -> Decoded in
      guard let points else { return Decoded(image: NSImage(contentsOfFile: file)) }
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: points * 2,
      ]
      guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: file) as CFURL, nil),
        let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
      else { return Decoded(image: nil) }
      return Decoded(image: NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2)))
    }.value
    if let image = decoded.image { cache.setObject(image, forKey: key(path, points)) }
    return decoded.image
  }
}

/// The pictures the preview steps through and the one shown.
struct ImagePreviewState: Equatable {
  var paths: [String]
  var index: Int

  var path: String { paths[min(max(index, 0), paths.count - 1)] }

  /// The preview opened at `path` among a group's pictures; on its own when the group does not have it.
  static func at(_ path: String, in group: [String]) -> ImagePreviewState {
    guard let index = group.firstIndex(of: path) else { return ImagePreviewState(paths: [path], index: 0) }
    return ImagePreviewState(paths: group, index: index)
  }
}

extension ChatSession {
  /// Every picture of the session in order (model.ts `galleryOf`): what you sent, what the agent's calls made or read
  /// (a subagent's too), what its words named in Markdown and then the pictures sent with them.
  var gallery: [String] {
    var out: [String] = []
    func add(_ items: [ChatItemState]) {
      for item in items {
        switch item {
        case .user(let user): out += user.files.filter(GuiAttachments.isImagePath)
        case .text(_, let text, _):
          out += RenderedBlock.picturePaths(text.blocks, cwd: cwd)
          out += text.images
        case .tool(let tool):
          out += tool.images
          add(tool.children)
        default: break
        }
      }
    }
    add(items)
    var seen: Set<String> = []
    return out.filter { seen.insert($0).inserted }
  }

  /// The composer's own pictures, in its order: a preview group apart from the session's (model.ts `draftGalleryOf`).
  var draftGallery: [String] { draft.attachments.filter(\.image).map(\.path) }
}

struct ImagePreviewView: View {
  @Binding var state: ImagePreviewState?
  @State private var scale: Double?
  @State private var offset = CGSize.zero
  @State private var dragStart: CGSize?
  @State private var pinchStart: (scale: Double, offset: CGSize)?
  /// The picture shown, once decoded.
  @State private var loaded: (path: String, image: NSImage?)?
  @State private var copied = false
  @State private var stageSize = ImageZoom.Size(w: 0, h: 0)
  @State private var imageSize = ImageZoom.Size(w: 0, h: 0)
  /// The stage in the window (SwiftUI's global space), for the wheel, which AppKit reports in the window.
  @State private var stageFrame = CGRect.zero
  @State private var wheel: Any?
  @FocusState private var focused: Bool

  /// Two scales or offsets closer than this are the same (ImagePreview.tsx `EPSILON`).
  static let epsilon = 0.001
  /// How long 已复制 stays (ImagePreview.tsx `COPIED_MS`).
  static let copiedFor = Duration.milliseconds(1200)

  var body: some View {
    if let preview = state {
      let image = loaded?.path == preview.path ? loaded?.image : ChatImages.cached(preview.path)
      VStack(spacing: 0) {
        bar(preview, image)
        Divider()
        GeometryReader { geo in
          stage(preview, image, geo.size)
        }
      }
      .background(.background, in: .rect(cornerRadius: 14))
      .clipShape(.rect(cornerRadius: 14))
      .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
      .padding(.horizontal, 24)
      .padding(.vertical, 20)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.black.opacity(0.2).onTapGesture { state = nil })
      .focusable()
      .focusEffectDisabled()
      .focused($focused)
      .onAppear {
        focused = true
        watchWheel()
      }
      .onDisappear(perform: unwatchWheel)
      .task(id: preview.path) {
        let path = preview.path
        loaded = (path, await ChatImages.load(path))
      }
      .onKeyPress(.escape) {
        state = nil
        return .handled
      }
      .onKeyPress(.leftArrow) { step(-1) }
      .onKeyPress(.rightArrow) { step(1) }
      .onChange(of: preview.index) {
        scale = nil
        offset = .zero
        copied = false
      }
    }
  }

  private func size(_ image: NSImage?) -> ImageZoom.Size {
    ImageZoom.Size(w: Double(image?.size.width ?? 0), h: Double(image?.size.height ?? 0))
  }

  /// Fitted: as it opened, or zoomed back to the fitted scale and centred (ImagePreview.tsx `fitted`).
  static func isFitted(scale: Double?, fit: Double, offset: CGSize) -> Bool {
    guard let scale else { return true }
    return abs(scale - fit) < epsilon && abs(offset.width) < epsilon && abs(offset.height) < epsilon
  }

  private var fitScale: Double { ImageZoom.fitScale(imageSize, stageSize) }
  private var shownScale: Double { scale ?? fitScale }
  private var fitted: Bool { Self.isFitted(scale: scale, fit: fitScale, offset: offset) }

  private func bar(_ preview: ImagePreviewState, _ image: NSImage?) -> some View {
    HStack(spacing: 10) {
      Text(verbatim: (preview.path as NSString).lastPathComponent).font(.system(size: 13, weight: .medium))
        .lineLimit(1)
      if preview.paths.count > 1 {
        Text(verbatim: "\(preview.index + 1) / \(preview.paths.count)").font(.system(size: 12)).foregroundStyle(
          .tertiary)
      }
      Spacer(minLength: 8)
      Group {
        Button {
          zoom(by: 1 / ImageZoom.step)
        } label: {
          Image(systemName: "minus")
        }
        .help(Text("缩小 ⌘−"))
        .keyboardShortcut("-", modifiers: .command)
        Text(verbatim: ImageZoom.ratioLabel(shownScale)).monospacedDigit().foregroundStyle(.secondary)
          .frame(minWidth: 40)
        Button {
          zoom(by: ImageZoom.step)
        } label: {
          Image(systemName: "plus")
        }
        .help(Text("放大 ⌘+"))
        .keyboardShortcut("=", modifiers: .command)
        Button("适应窗口", action: fitView)
          .keyboardShortcut("0", modifiers: .command)
          .disabled(fitted)
        Divider().frame(height: 14)
        Button {
          NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: preview.path)])
        } label: {
          Image(systemName: "folder")
        }
        .help(Text("在 Finder 中显示"))
        Button {
          guard let image else { return }
          NSPasteboard.general.clearContents()
          NSPasteboard.general.writeObjects([image])
          copied = true
        } label: {
          copied ? Text("已复制") : Text("复制图片")
        }
        .task(id: copied) {
          guard copied else { return }
          try? await Task.sleep(for: Self.copiedFor)
          if !Task.isCancelled { copied = false }
        }
        Divider().frame(height: 14)
        Button {
          state = nil
        } label: {
          Image(systemName: "xmark")
        }
        .help(Text("关闭"))
      }
      .buttonStyle(.stateText)
      .font(.system(size: 12))
    }
    .padding(.horizontal, 16)
    .frame(height: 44)
  }

  private func stage(_ preview: ImagePreviewState, _ image: NSImage?, _ geo: CGSize) -> some View {
    let stage = ImageZoom.Size(w: Double(geo.width), h: Double(geo.height))
    let picture = size(image)
    let shown = scale ?? ImageZoom.fitScale(picture, stage)
    return ZStack {
      // A click beside the picture closes the preview (ImagePreview.tsx: a click on the empty stage).
      Color(nsColor: .windowBackgroundColor).opacity(0.5)
        .onTapGesture { state = nil }
      if let image {
        PreviewPicture(image: image, gif: (preview.path as NSString).pathExtension.lowercased() == "gif")
          .interpolation(shown > 2 ? .none : .high)
          .frame(width: picture.w * shown, height: picture.h * shown)
          .overlay(Rectangle().strokeBorder(.separator))
          .onTapGesture(count: 2, perform: toggleFit)
          .offset(offset)
      } else {
        Text(verbatim: (preview.path as NSString).lastPathComponent).foregroundStyle(.secondary)
      }
      if preview.paths.count > 1 {
        HStack {
          stepButton("chevron.left", -1).opacity(preview.index > 0 ? 1 : 0)
          Spacer()
          stepButton("chevron.right", 1).opacity(preview.index < preview.paths.count - 1 ? 1 : 0)
        }
        .padding(.horizontal, 20)
      }
    }
    .contentShape(.rect)
    .clipped()
    .gesture(
      DragGesture(minimumDistance: 2)
        .onChanged { drag in
          guard ImageZoom.canPan(picture, shown, stage) else { return }
          let start = dragStart ?? offset
          dragStart = start
          let next = ImageZoom.clampOffset(
            GuiPoint(x: start.width + drag.translation.width, y: start.height + drag.translation.height), picture,
            shown, stage)
          offset = CGSize(width: next.x, height: next.y)
        }
        .onEnded { _ in dragStart = nil }
    )
    .simultaneousGesture(
      MagnifyGesture()
        .onChanged { pinch in
          let start = pinchStart ?? (shown, offset)
          pinchStart = start
          // Around where the pinch began, from the stage's centre.
          let at = GuiPoint(
            x: Double(pinch.startLocation.x) - stage.w / 2, y: Double(pinch.startLocation.y) - stage.h / 2)
          let to = ImageZoom.clampScale(start.scale * pinch.magnification)
          let moved = ImageZoom.zoomOffset(
            GuiPoint(x: start.offset.width, y: start.offset.height), from: start.scale, to: to, at: at)
          let kept = ImageZoom.clampOffset(moved, picture, to, stage)
          scale = to
          offset = CGSize(width: kept.x, height: kept.y)
        }
        .onEnded { _ in pinchStart = nil }
    )
    .onGeometryChange(for: CGRect.self) {
      $0.frame(in: .global)
    } action: {
      stageFrame = $0
    }
    .onAppear { remember(stage, picture) }
    .onChange(of: geo) { remember(stage, picture) }
    .onChange(of: preview.path) { remember(stage, picture) }
    .onChange(of: picture) { remember(stage, picture) }
  }

  private func remember(_ stage: ImageZoom.Size, _ picture: ImageZoom.Size) {
    stageSize = stage
    imageSize = picture
  }

  private func stepButton(_ symbol: String, _ delta: Int) -> some View {
    Button {
      _ = step(delta)
    } label: {
      Image(systemName: symbol)
        .font(.system(size: 13, weight: .semibold))
        .frame(width: 32, height: 32)
        .background(.background, in: .circle)
        .overlay(Circle().strokeBorder(.separator))
    }
    .buttonStyle(StateButtonStyle(onFill: true))
  }

  private func step(_ delta: Int) -> KeyPress.Result {
    guard var next = state, next.paths.indices.contains(next.index + delta) else { return .ignored }
    next.index += delta
    state = next
    return .handled
  }

  private func fitView() {
    scale = nil
    offset = .zero
  }

  /// Double click: 100 % from the fitted view, the fitted view from any other (ImagePreview.tsx `toggleFit`).
  private func toggleFit() {
    if fitted && abs(shownScale - 1) > Self.epsilon {
      setScale(1, at: GuiPoint(x: 0, y: 0))
    } else {
      fitView()
    }
  }

  private func zoom(by factor: Double) {
    setScale(ImageZoom.clampScale(shownScale * factor), at: GuiPoint(x: 0, y: 0))
  }

  /// Zooms to `to` keeping the stage point `at` (from its centre) where it is.
  private func setScale(_ to: Double, at: GuiPoint) {
    let from = shownScale
    let moved = ImageZoom.zoomOffset(GuiPoint(x: offset.width, y: offset.height), from: from, to: to, at: at)
    let kept = ImageZoom.clampOffset(moved, imageSize, to, stageSize)
    scale = to
    offset = CGSize(width: kept.x, height: kept.y)
  }

  // MARK: - The wheel

  /// A wheel event in the stage (ImagePreview.tsx `onWheel`), in the stage's points from its centre: with ⌘ or ⌃ (a
  /// trackpad pinch reads as one in the browser) it zooms around the pointer, plain it moves a picture larger than the
  /// stage. `dx` / `dy` are the browser's (positive: content scrolled right / down). Nil when nothing changes.
  static func wheel(
    dx: Double, dy: Double, zooms: Bool, at: GuiPoint, scale: Double, offset: CGSize, image: ImageZoom.Size,
    stage: ImageZoom.Size
  ) -> (scale: Double, offset: CGSize)? {
    guard image.w > 0, image.h > 0 else { return nil }
    if zooms {
      let to = ImageZoom.clampScale(scale * exp(-dy * 0.01))
      let moved = ImageZoom.zoomOffset(GuiPoint(x: offset.width, y: offset.height), from: scale, to: to, at: at)
      let kept = ImageZoom.clampOffset(moved, image, to, stage)
      return (to, CGSize(width: kept.x, height: kept.y))
    }
    guard ImageZoom.canPan(image, scale, stage) else { return nil }
    let kept = ImageZoom.clampOffset(
      GuiPoint(x: offset.width - dx, y: offset.height - dy), image, scale, stage)
    return (scale, CGSize(width: kept.x, height: kept.y))
  }

  /// SwiftUI has no wheel gesture: a local monitor takes the wheel events over the stage while the preview is open,
  /// so the transcript under it does not scroll either.
  private func watchWheel() {
    unwatchWheel()
    // The window the preview opened in: it opens on a click there, so that window is key.
    weak let owner = NSApp.keyWindow
    wheel = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
      guard let window = event.window, window === owner, let content = window.contentView else { return event }
      let point = CGPoint(x: event.locationInWindow.x, y: content.bounds.height - event.locationInWindow.y)
      guard stageFrame.contains(point) else { return event }
      // AppKit's deltas are the other way round, and in lines for a wheel that is not precise.
      let unit = event.hasPreciseScrollingDeltas ? 1.0 : 16.0
      let at = GuiPoint(x: Double(point.x - stageFrame.midX), y: Double(point.y - stageFrame.midY))
      let zooms = event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control)
      if let next = Self.wheel(
        dx: -Double(event.scrollingDeltaX) * unit, dy: -Double(event.scrollingDeltaY) * unit, zooms: zooms, at: at,
        scale: shownScale, offset: offset, image: imageSize, stage: stageSize)
      {
        scale = next.scale
        offset = next.offset
      }
      return nil
    }
  }

  private func unwatchWheel() {
    if let wheel { NSEvent.removeMonitor(wheel) }
    wheel = nil
  }
}

/// The picture in the preview: an image, or for a GIF a view that plays it (the browser's `<img>` does).
private struct PreviewPicture: View {
  let image: NSImage
  let gif: Bool
  private var quality: Image.Interpolation = .high

  init(image: NSImage, gif: Bool) {
    self.image = image
    self.gif = gif
  }

  func interpolation(_ quality: Image.Interpolation) -> PreviewPicture {
    var copy = self
    copy.quality = quality
    return copy
  }

  var body: some View {
    if gif {
      AnimatedImage(image: image)
    } else {
      Image(nsImage: image).resizable().interpolation(quality)
    }
  }
}

/// An NSImageView that animates the GIF it shows, scaled to the frame SwiftUI gives it.
private struct AnimatedImage: NSViewRepresentable {
  let image: NSImage

  func makeNSView(context: Context) -> NSImageView {
    let view = NSImageView()
    view.animates = true
    view.imageScaling = .scaleAxesIndependently
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    view.image = image
    return view
  }

  func updateNSView(_ view: NSImageView, context: Context) {
    if view.image !== image { view.image = image }
  }
}
