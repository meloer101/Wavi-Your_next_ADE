// `wavi-file://<worktree id>/<path>` (PRD F17 v1.300), the port of host.ts's `serveWorktreeFile` and file-scheme.ts's
// `lookupFile`: a worktree's files, read-only, for its own pages. Registered only on the local data store's web views
// of that worktree, so a web site's view has no handler at all. GET and HEAD only (405), symlinks resolved and the real
// file kept inside the real worktree (403), dotfiles (`.env*`, `.git/config`; asked for or a symlink's target), folders
// and missing files 404, one Range (206 / 416), the Content-Type table. Only a main-frame navigation or a `wavi-file:`
// page of the same worktree gets a file (`fileRequestAllowed`; a request WebKit names no page for is neither): an http
// page of this worktree cannot pull one in. Files stream in 512 KiB chunks read off the main actor.
import Foundation
import WaviKit
import WebKit

@MainActor
final class WorktreeFileScheme: NSObject, WKURLSchemeHandler {
  let worktree: String
  private let id: String
  /// The tasks being served (not stopped by WebKit, not finished); only these get more. It holds the live ones, not the
  /// ended ones, since an ended task's identifier comes back for a later task.
  private var live = Set<ObjectIdentifier>()

  #if DEBUG
    /// Every request answered, as `<status> <url>` (the browser check reads it).
    static var answered: [String] = []
  #endif

  init(worktree: String) {
    self.worktree = worktree
    id = BrowserRules.worktreeKey(worktree)
  }

  static let chunk = 512 * 1024
  private static let headers = [
    "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff",
    "Content-Security-Policy": "frame-ancestors 'self'",
  ]

  func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
    let request = task.request
    let url = request.url?.absoluteString ?? ""
    let method = request.httpMethod ?? "GET"
    if method != "GET" && method != "HEAD" { return refuse(task, 405, "Method not allowed") }
    guard let address = BrowserRules.parseFileAddress(url) else { return refuse(task, 403, "Forbidden") }
    if address.id != id { return refuse(task, 404, "Not found") }
    // WebKit names the page a subresource is for: the request's own URL for a main-frame navigation. No name is not
    // taken as the main frame (fail-closed).
    let page = request.mainDocumentURL?.absoluteString
    let mainFrame = BrowserRules.isMainFrame(url: url, mainDocument: page, viewUrl: webView.url?.absoluteString)
    guard BrowserRules.fileRequestAllowed(mainFrame: mainFrame, url: url, initiatorUrl: page) else {
      return refuse(task, 403, "Forbidden")
    }
    let range = request.value(forHTTPHeaderField: "Range")
    let root = worktree
    let key = ObjectIdentifier(task)
    live.insert(key)
    let path = address.path
    Task { @MainActor [weak self] in
      let found = await Task.detached { Self.lookup(root: root, path: path) }.value
      await self?.serve(task, key: key, found: found, range: range, head: method == "HEAD")
    }
  }

  func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
    live.remove(ObjectIdentifier(task))
  }

  private func serve(
    _ task: any WKURLSchemeTask, key: ObjectIdentifier, found: Lookup, range header: String?, head: Bool
  )
    async
  {
    guard live.contains(key) else { return }
    guard case .file(let file, let size) = found else {
      live.remove(key)
      if case .status(let status) = found { refuse(task, status, status == 403 ? "Forbidden" : "Not found") }
      return
    }
    let range = BrowserRules.parseRange(header, size: size)
    if range == .unsatisfiable {
      live.remove(key)
      return refuse(
        task, 416, "Range not satisfiable", extra: ["Content-Range": "bytes */\(size)", "Accept-Ranges": "bytes"])
    }
    var start = 0
    var end = size - 1
    if case .bytes(let s, let e)? = range { (start, end) = (s, e) }
    let length = size == 0 ? 0 : end - start + 1
    var fields = Self.headers
    fields["Content-Type"] = BrowserRules.mimeOf(file)
    fields["Content-Length"] = String(length)
    fields["Accept-Ranges"] = "bytes"
    if range != nil { fields["Content-Range"] = "bytes \(start)-\(end)/\(size)" }
    let status = range != nil ? 206 : 200
    respond(task, status, fields)
    if head || length == 0 {
      finish(task, key)
      return
    }
    var offset = start
    while offset <= end {
      let count = min(Self.chunk, end - offset + 1)
      let at = offset
      let data = await Task.detached { Self.read(file, at: at, count: count) }.value
      guard live.contains(key) else { return }
      guard let data, !data.isEmpty else {
        task.didFailWithError(URLError(.cannotOpenFile))
        live.remove(key)
        return
      }
      task.didReceive(data)
      offset += data.count
    }
    finish(task, key)
  }

  private func finish(_ task: any WKURLSchemeTask, _ key: ObjectIdentifier) {
    guard live.contains(key) else { return }
    task.didFinish()
    live.remove(key)
  }

  private func respond(_ task: any WKURLSchemeTask, _ status: Int, _ fields: [String: String]) {
    let url = task.request.url ?? URL(string: "wavi-file://invalid/")!
    #if DEBUG
      Self.answered.append("\(status) \(url.absoluteString)")
    #endif
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!
    task.didReceive(response)
  }

  private func refuse(_ task: any WKURLSchemeTask, _ status: Int, _ text: String, extra: [String: String] = [:]) {
    var fields = Self.headers.merging(extra) { _, new in new }
    fields["Content-Type"] = "text/plain; charset=utf-8"
    respond(task, status, fields)
    task.didReceive(Data(text.utf8))
    task.didFinish()
  }

  // MARK: - The file system (file-scheme.ts lookupFile)

  enum Lookup: Sendable {
    case file(String, size: Int)
    case status(Int)
  }

  /// The real file `path` names inside `root`: 403 when a symlink leads out of the root, 404 when it is missing, a
  /// folder or a dotfile.
  nonisolated static func lookup(root: String, path: String) -> Lookup {
    if BrowserRules.hasDotSegment(path) { return .status(404) }
    guard let realRoot = realPath(root) else { return .status(404) }
    let joined = path.isEmpty ? realRoot : (realRoot as NSString).appendingPathComponent(path)
    guard let real = realPath(joined) else { return .status(404) }
    if !BrowserRules.isInside(root: realRoot, target: real) { return .status(403) }
    // A symlink inside the worktree to its own `.env` or `.git/config`.
    if BrowserRules.resolvesToDotfile(realRoot: realRoot, real: real) { return .status(404) }
    var info = stat()
    guard stat(real, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .status(404) }
    return .file(real, size: Int(info.st_size))
  }

  /// The OS's own spelling of a path, symlinks resolved (`realpath.native`); nil when it does not exist.
  nonisolated static func realPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }

  nonisolated static func read(_ file: String, at offset: Int, count: Int) -> Data? {
    guard let handle = FileHandle(forReadingAtPath: file) else { return nil }
    defer { try? handle.close() }
    do {
      try handle.seek(toOffset: UInt64(offset))
      return try handle.read(upToCount: count)
    } catch {
      return nil
    }
  }
}
