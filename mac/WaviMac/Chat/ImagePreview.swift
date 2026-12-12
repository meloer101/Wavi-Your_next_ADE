// The image preview (src/renderer/gui/ImagePreview.tsx, image-zoom.ts; PRD F23 v1.246, Figma 147E): a picture of the
// session over the chat, every picture of the session one ‹ › away. Its bar: the name and N / M, − ratio + 适应窗口,
// 在 Finder 中显示, 复制图片, ×. Fitted at first (never above 100 %); ⌘+ / ⌘− and pinching zoom around the pointer,
// dragging moves a picture larger than the stage, ← → step, Esc closes. The view math is WaviKit's ImageZoom.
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
}

extension ChatSession {
  /// Every picture of the session in order (model.ts `galleryOf`): what you sent, what the agent's calls made or read
  /// (a subagent's too).
  var gallery: [String] {
    var out: [String] = []
    func add(_ items: [ChatItemState]) {
      for item in items {
        switch item {
        case .user(let user): out += user.files.filter(GuiAttachments.isImagePath)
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
}

struct ImagePreviewView: View {
  @Binding var state: ImagePreviewState?
  @State private var scale: Double?
  @State private var offset = CGSize.zero
  @State private var dragStart: CGSize?
  @State private var pinchStart: Double?
  /// The picture shown, once decoded.
  @State private var loaded: (path: String, image: NSImage?)?
  @FocusState private var focused: Bool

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
      .onAppear { focused = true }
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
      }
    }
  }

  private func size(_ image: NSImage?) -> ImageZoom.Size {
    ImageZoom.Size(w: Double(image?.size.width ?? 0), h: Double(image?.size.height ?? 0))
  }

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
        Button("适应窗口") {
          scale = nil
          offset = .zero
        }
        .keyboardShortcut("0", modifiers: .command)
        Divider().frame(height: 14)
        Button {
          NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: preview.path)])
        } label: {
          Image(systemName: "folder")
        }
        .help(Text("在 Finder 中显示"))
        Button("复制图片") {
          guard let image else { return }
          NSPasteboard.general.clearContents()
          NSPasteboard.general.writeObjects([image])
        }
        Divider().frame(height: 14)
        Button {
          state = nil
        } label: {
          Image(systemName: "xmark")
        }
        .help(Text("关闭"))
      }
      .buttonStyle(.plain)
      .font(.system(size: 12))
    }
    .padding(.horizontal, 16)
    .frame(height: 44)
  }

  @State private var stageSize = ImageZoom.Size(w: 0, h: 0)
  @State private var imageSize = ImageZoom.Size(w: 0, h: 0)

  private var shownScale: Double { scale ?? ImageZoom.fitScale(imageSize, stageSize) }

  private func stage(_ preview: ImagePreviewState, _ image: NSImage?, _ geo: CGSize) -> some View {
    let stage = ImageZoom.Size(w: Double(geo.width), h: Double(geo.height))
    let picture = size(image)
    let shown = scale ?? ImageZoom.fitScale(picture, stage)
    return ZStack {
      Color(nsColor: .windowBackgroundColor).opacity(0.5)
      if let image {
        Image(nsImage: image)
          .resizable()
          .interpolation(shown > 2 ? .none : .high)
          .frame(width: picture.w * shown, height: picture.h * shown)
          .overlay(Rectangle().strokeBorder(.separator))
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
      DragGesture()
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
          let start = pinchStart ?? shown
          pinchStart = start
          setScale(ImageZoom.clampScale(start * pinch.magnification), at: GuiPoint(x: 0, y: 0))
        }
        .onEnded { _ in pinchStart = nil }
    )
    .onAppear { remember(stage, picture) }
    .onChange(of: geo) { remember(stage, picture) }
    .onChange(of: preview.path) { remember(stage, picture) }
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
    .buttonStyle(.plain)
  }

  private func step(_ delta: Int) -> KeyPress.Result {
    guard var next = state, next.paths.indices.contains(next.index + delta) else { return .ignored }
    next.index += delta
    state = next
    return .handled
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
}
