// Files into a running session by hand (PRD F19; src/renderer/terminal/file-input.ts, session-io.ts `insertPaths` /
// `insertIntoTerminal`): the toolbar's paperclip, files dropped on its terminal (from Finder or the 文件 view, folders
// too), or ⌘V of files copied in Finder or of a picture (a screenshot copied with ⌃⇧⌘4, an image copied in a browser),
// which is saved to a file first (PastedImages). Their paths go into the input line the way each agent turns image
// paths into attachments (WaviKit's TerminalAttachments); a GUI session's composer takes them as attachments. The 文件
// view's 插入路径到终端 types `@<path> ` the same way, unless a confirmation or choice menu is over the input line. The
// right panel's shells take no files (TerminalArea.tsx attaches file input to session terminals only).
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WaviCore
import WaviKit

@MainActor
enum TerminalFileInput {
  /// What the input reaches: the workspace, its terminals and GUI sessions' composers, and the windows (a link in a
  /// secondary window opens outside Wavi). Set once by WaviMacApp.
  private(set) static var store: WorkspaceStore?
  private(set) static var terminals: Terminals?
  private(set) static var chats: ChatStore?
  private(set) static var windows: AppWindows?

  static func connect(store: WorkspaceStore, terminals: Terminals, chats: ChatStore, windows: AppWindows) {
    self.store = store
    self.terminals = terminals
    self.chats = chats
    self.windows = windows
    InspectorPanels.shared.store = store
  }

  #if DEBUG
    /// What was written, by terminal (the checks read it).
    static var written: [(session: String, data: String)] = []
    /// The checks keep the text from reaching a process: it is only noted.
    static var dryRun = false
  #endif

  // MARK: - Reading a drop or a paste

  /// Whether the pasteboard carries files (Finder's, or a row of the 文件 view).
  static func hasFiles(_ pasteboard: NSPasteboard) -> Bool {
    pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
  }

  private static func filePaths(_ pasteboard: NSPasteboard) -> [String] {
    let urls =
      pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    return urls.map(\.path).filter { !$0.isEmpty }
  }

  /// A drop on a session's terminal: the paths are read from the drag now, and go in once the files only this app may
  /// read are copied (`kept`, off the main thread, so a large screen recording does not stop the window). False when
  /// the drag carries no files.
  static func drop(_ pasteboard: NSPasteboard, into session: String) -> Bool {
    let paths = filePaths(pasteboard)
    guard !paths.isEmpty else { return false }
    Task { add(session, await kept(paths)) }
    return true
  }

  /// The dropped files' paths; a file only this app may read (the screenshot thumbnail's `NSIRD_` folder) is copied
  /// into Wavi's attachments folder first (`filesKeepDropped`), off the main thread.
  static func kept(_ paths: [String]) async -> [String] {
    let attachments = PastedImages.folder.path
    return await Task.detached(priority: .userInitiated) {
      paths.map { path in
        guard TerminalAttachments.isDragTempPath(path) else { return path }
        return (try? AttachmentFiles.keepDropped(path, attachments: attachments)) ?? path
      }
    }.value
  }

  #if DEBUG
    /// The paths a drop of this pasteboard puts in (the checks read them).
    static func droppedPaths(_ pasteboard: NSPasteboard) async -> [String] { await kept(filePaths(pasteboard)) }
  #endif

  /// What a paste carries that is not text for the terminal (`pastedFiles`): Finder files' paths, or pictures saved to
  /// files when it holds no text (many apps copy a picture and its text together; the text wins). Nil for ordinary
  /// text, which the terminal pastes as always.
  static func pastedPaths(_ pasteboard: NSPasteboard) -> [String]? {
    let paths = filePaths(pasteboard)
    if !paths.isEmpty { return paths }
    if let text = pasteboard.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return nil
    }
    let saved = savedImages(pasteboard)
    return saved.isEmpty ? nil : saved
  }

  /// What a drop on a GUI session's composer carries: its files, or with none its pictures saved to files. A picture
  /// dragged out of a browser comes as data with its address as text; a drop takes the picture (Chromium makes it a
  /// file in the Electron app's drop), where a paste would take the text.
  static func droppedFiles(_ pasteboard: NSPasteboard) -> [String] {
    let paths = filePaths(pasteboard)
    return paths.isEmpty ? savedImages(pasteboard) : paths
  }

  /// The pasteboard's pictures, each saved to a file (`savedImage`).
  private static func savedImages(_ pasteboard: NSPasteboard) -> [String] {
    (pasteboard.pasteboardItems ?? []).compactMap(savedImage)
  }

  /// One pasteboard item's picture as a file: PNG, JPEG, GIF and WebP as they are (`imageExtension`), a TIFF-only
  /// picture (some apps copy only that) as PNG.
  private static func savedImage(_ item: NSPasteboardItem) -> String? {
    for type in item.types {
      guard let mime = UTType(type.rawValue)?.preferredMIMEType, let ext = TerminalAttachments.imageExtension(mime),
        let data = item.data(forType: type)
      else { continue }
      return PastedImages.save(data, extension: ext)
    }
    guard let tiff = item.data(forType: .tiff),
      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    else { return nil }
    return PastedImages.save(png, extension: "png")
  }

  // MARK: - Into a session

  /// `insertPaths`, then the session's terminal gets the keyboard (`addFiles`): a CLI session's input line gets the
  /// paths as its agent reads them, a GUI session's composer gets them as attachments. Nothing for a shell of the right
  /// panel or a session that is gone.
  static func add(_ session: String, _ paths: [String]) {
    guard !paths.isEmpty, let store, let record = store.session(session) else { return }
    if record.gui == true {
      guard let chats else { return }
      let chat = chats.session(session)
      for path in paths where !chat.draft.attachments.contains(where: { $0.path == path }) {
        chat.draft.attachments.append(AttachmentState(path: path))
      }
      return
    }
    let bracketed = terminals?.sendBracketedPaste(session) ?? false
    let style = SessionInput.attachmentStyle(session, kind: record.kind)
    let data = TerminalAttachments.input(paths, style: style, bracketed: bracketed)
    write(session, data)
    focusTerminalView(session)
  }

  /// 插入路径到终端 (files/actions.ts `insertPath`): `@<path> ` (a folder with its slash) in the session's input line, as
  /// typed text, then its terminal gets the keyboard; a GUI session's composer gets the text. The reason it was not
  /// put in (a confirmation or a choice menu is over the input line), or nil.
  static func insertPath(_ path: String, dir: Bool, session: String) -> String? {
    guard let store, let record = store.session(session) else { return String(ui: "没有放进终端") }
    if record.gui == true {
      guard let chats else { return String(ui: "没有放进终端") }
      let chat = chats.session(session)
      let text = SendProtocol.normalizeSendText(TerminalAttachments.pathText(path, dir: dir))
      let draft = chat.draft.text
      chat.draft.text =
        draft.isEmpty ? text : draft.last.map { $0.isWhitespace } == true ? draft + text : draft + " " + text
      return nil
    }
    defer { focusTerminalView(session) }
    if let reason = terminals?.sendRefusal(session, record.kind) { return reason }
    let data = TerminalAttachments.pathInput(path, dir: dir, bracketed: terminals?.sendBracketedPaste(session) ?? false)
    if data.isEmpty { return nil }
    return write(session, data) ? nil : String(ui: "没有放进终端")
  }

  /// The paperclip (SessionHeader.tsx, `uiPickFiles`): files and folders, several at once, starting in the session's
  /// worktree; the picked paths go in as dropped ones do.
  static func pick(session: String) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = true
    panel.treatsFilePackagesAsDirectories = true
    panel.prompt = String(ui: "添加")
    if let path = store?.worktree(of: session)?.path { panel.directoryURL = URL(fileURLWithPath: path) }
    panel.begin { response in
      guard response == .OK else { return }
      let paths = panel.urls.map(\.path)
      Task { @MainActor in add(session, paths) }
    }
  }

  /// Writes to a session's running process on its send queue, behind any send in flight (session-io.ts `insertPaths`,
  /// `insertIntoTerminal`); false when it is not running.
  @discardableResult
  private static func write(_ session: String, _ data: String) -> Bool {
    guard !data.isEmpty else { return false }
    #if DEBUG
      written.append((session, data))
      if dryRun { return true }
    #endif
    guard let io = terminals?.sendIO(session) else { return false }
    Task { try? await SessionInput.queue.send(session, [.write(data)], io: io) }
    // Something is in the input line now, as if typed (typing.ts `noteInserted`): Wavi's own sends hold off.
    SessionInput.noteInserted(session)
    TerminalInput.typed?(session, data)
    return true
  }
}

/// The toolbar's paperclip (Figma 143A; SessionHeader.tsx): its own glass capsule, the files' paths into the session
/// shown when it is pressed (read then, so a switch leaves the button as it is).
struct AttachFilesButton: View {
  let panes: PaneLayout

  var body: some View {
    Button { [panes] in
      let session = panes.current
      if !session.isEmpty { TerminalFileInput.pick(session: session) }
    } label: {
      Label("添加文件或文件夹", systemImage: "paperclip")
    }
    .help(Text("添加文件或文件夹 · 也可以拖进终端，或 ⌘V 粘贴截图"))
  }
}

/// The terminal a drag with files is over (`data-file-drop`): its pane draws the dashed outline (Figma 143A).
@MainActor
@Observable
final class TerminalDrops {
  static let shared = TerminalDrops()
  var target: String?
}
