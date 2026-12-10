// How a GUI message's attachments reach the agent: image blocks or paths in the text. Port of the attachment helpers in
// src/main/gui/launch.ts (isImagePath, MAX_INLINE_IMAGE_BYTES, splitAttachments, withPaths, takesSystemPromptArgs).

public enum GuiAttachments {
  /// Image bytes inlined in one message, at most: the message is one stdin line. Images past it go as paths.
  public static let maxInlineImageBytes = 20 * 1024 * 1024

  /// Claude and ACP agents get png / jpg / gif / webp as image blocks; Codex reads them from the path.
  public static func isImagePath(_ path: String) -> Bool {
    let lower = path.lowercased()
    return [".png", ".jpg", ".jpeg", ".gif", ".webp"].contains { lower.hasSuffix($0) }
  }

  /// The attachments sent as image blocks (`image` reads one; nil when the agent takes none) and the rest, named by
  /// path in the text.
  @MainActor
  public static func split(
    _ attachments: [String], image: (@MainActor (String) async -> ImageBlock?)?
  ) async -> (images: [ImageBlock], paths: [String]) {
    var images: [ImageBlock] = []
    var paths: [String] = []
    var bytes = 0
    for path in attachments {
      var block: ImageBlock?
      if let image, isImagePath(path), bytes < maxInlineImageBytes { block = await image(path) }
      // `data` is base64: ASCII, so its UTF-16 length is the TS `data.length`.
      let size = block.map { ($0.data.utf8.count * 3 + 3) / 4 } ?? 0
      if let block, bytes + size <= maxInlineImageBytes {
        images.append(block)
        bytes += size
      } else {
        paths.append(path)
      }
    }
    return (images, paths)
  }

  /// Attachments that are not sent as images go into the text as paths, one per line (as F19 drops them).
  public static func withPaths(_ text: String, _ paths: [String]) -> String {
    if paths.isEmpty { return text }
    let joined = paths.joined(separator: "\n")
    return JSText.trim(text).isEmpty ? joined : "\(text)\n\n\(joined)"
  }

  /// Whether dispatch's system prompt goes on this protocol's command line (ACP agents' TUI flags do not apply).
  public static func takesSystemPromptArgs(_ proto: GuiProtocol) -> Bool { proto != .acp }
}
