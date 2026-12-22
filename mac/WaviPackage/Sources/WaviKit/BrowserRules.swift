// The built-in browser's rules (PRD F17 · 浏览器, v1.298, v1.300): the port of src/shared/browser.ts's address and page
// parts (which URLs load, the address field, local vs LAN vs web, pop-ups), src/main/browser/partition.ts (the
// worktree's id), src/main/browser/file-scheme.ts's pure parts (`wavi-file:` addresses, the inside-the-worktree check,
// Content-Type, Range, which requests get files), src/main/browser/remembered.ts's `sanitizeRemembered`, the view-model's
// port tags (src/renderer/panels/browser/view-model.ts) and the terminal's `openableUrl` (src/renderer/terminal/links.ts).
// URLs are read with WebURL (`new URL`), regexes run by JSRegex, as JavaScript does. The rules are Swift's own since
// 2026-12-22: Vectors/browser-rules.json, once written by the TS, is now a hand-kept test table.
import CryptoKit
import Foundation

public enum BrowserRules {
  /// `FILE_SCHEME`: the read-only scheme that serves a worktree's files to its own pages.
  public static let fileScheme = "wavi-file"
  /// `MAX_URL_LENGTH`.
  public static let maxUrlLength = 8192
  /// The devices of the toolbar's phone menu (PRD v1.359 ③, Figma 160C), by their CSS viewport upright.
  public enum Device: String, CaseIterable, Sendable {
    case iPhone17Pro = "iphone-17-pro"
    case iPhoneSE = "iphone-se"
    case iPadMini = "ipad-mini"

    public var name: String {
      switch self {
      case .iPhone17Pro: "iPhone 17 Pro"
      case .iPhoneSE: "iPhone SE"
      case .iPadMini: "iPad mini"
      }
    }

    public var width: Int {
      switch self {
      case .iPhone17Pro: 402
      case .iPhoneSE: 375
      case .iPadMini: 744
      }
    }

    public var height: Int {
      switch self {
      case .iPhone17Pro: 874
      case .iPhoneSE: 667
      case .iPadMini: 1133
      }
    }

    /// Safari's on the device; nil for the iPad, whose Safari asks for desktop sites with the Mac's.
    public var userAgent: String? {
      self == .iPadMini
        ? nil
        : "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) "
          + "Version/26.0 Mobile/15E148 Safari/604.1"
    }
  }

  /// A device, upright or on its side.
  public struct Viewport: Equatable, Sendable {
    public var device: Device
    public var landscape: Bool

    public init(device: Device, landscape: Bool = false) {
      self.device = device
      self.landscape = landscape
    }

    /// The CSS width of the device's screen as held.
    public var width: Int { landscape ? device.height : device.width }
  }

  /// The width a device lays a page out at, from its viewport meta's `content` (nil: the page has none), as Electron's
  /// mobile emulation does (host.ts `applyEmulation`): `width=device-width`, or only an initial scale, is the device's
  /// own width; `width=<n>` is n (100…10 000); no meta, or one with neither, is 980 (PRD F17 · 浏览器).
  public static func mobileLayoutWidth(_ content: String?, deviceWidth: Int) -> Int {
    guard let content else { return 980 }
    var fields: [String: String] = [:]
    for part in content.split(whereSeparator: { $0 == "," || $0 == ";" }) {
      let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
      if pair.count == 2 { fields[pair[0]] = pair[1] }
    }
    if let width = fields["width"] {
      if width == "device-width" { return deviceWidth }
      if let number = Double(width), number.isFinite { return min(10000, max(100, Int(number.rounded()))) }
    }
    return fields["initial-scale"] != nil ? deviceWidth : 980
  }
  /// `MAX_PAGES` (host.ts): live pages in the app, across every worktree and tab; the least recently shown one beyond
  /// this is closed.
  public static let maxPages = 4
  /// `MAX_REMEMBERED` (remembered.ts).
  public static let maxRemembered = 200
  /// `POPUP_GESTURE_MS` / `POPUP_INTERVAL_MS`.
  public static let popupGestureMs = 1000.0
  public static let popupIntervalMs = 1000.0

  private static let localHost = JSRegex(
    #"^(localhost|127(?:\.\d{1,3}){3}|0\.0\.0\.0|\[::1?\]|[\w-]+\.(?:localhost|local|test))(?::\d+)?$"#,
    ignoreCase: true)
  private static let plainHttpHost = JSRegex(#"^\d{1,3}(?:\.\d{1,3}){3}(?::\d+)?$"#)
  private static let privateIPv4 = JSRegex(
    #"^(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01])|169\.254)\.\d{1,3}\.\d{1,3}$"#)
  private static let loopbackIPv4 = JSRegex(#"^127(?:\.\d{1,3}){3}$"#)
  private static let brackets = JSRegex(#"^\[|\]$"#)

  /// Only http(s) and the worktree's own `wavi-file:` pages are ever loaded (`isAllowedUrl`).
  public static func isAllowedUrl(_ url: String) -> Bool {
    guard let parsed = WebURL.parse(url) else { return false }
    return ["http", "https", fileScheme].contains(parsed.scheme)
  }

  public static func isFileUrl(_ url: String) -> Bool { WebURL.parse(url)?.scheme == fileScheme }

  /// `wavi-file://<worktree id>/<path relative to the worktree>`, each segment percent-encoded (`fileUrl`).
  public static func fileUrl(worktreeId: String, relativePath: String) -> String {
    let segments = relativePath.jsSplit("/").filter { !$0.isEmpty }.map(WebURL.encodeComponent)
    return "\(fileScheme)://\(worktreeId)/\(segments.joined(separator: "/"))"
  }

  private static let htmlFile = JSRegex(#"\.html?$"#, ignoreCase: true)

  /// Whether a file opens in the built-in browser rather than the source preview (`isHtmlFile`).
  public static func isHtmlFile(_ path: String) -> Bool { htmlFile.test(path) }

  /// Hosts whose TLS certificate is not checked (v1.298): this machine only (`isLoopbackHost`).
  public static func isLoopbackHost(_ hostname: String) -> Bool {
    let bare = MarkdownModel.jsLowercased(JSText.string(brackets.removingMatches(Array(hostname.utf16))))
    return bare == "localhost" || bare.hasSuffix(".localhost") || loopbackIPv4.test(bare) || bare == "::1"
  }

  public enum Address: Equatable, Sendable {
    case url(String)
    case error(String)
  }

  private static let portInput = JSRegex(#"^:?(\d{1,5})(\/.*)?$"#)
  private static let whitespace = JSRegex(#"\s"#)
  private static let schemePrefix = JSRegex(#"^([a-z][a-z\d+.-]*):"#, ignoreCase: true)
  private static let hostLike = JSRegex(#"^[\w.-]+:\d"#)
  private static let schemeSlashes = JSRegex(#"^[a-z][a-z\d+.-]*:\/\/"#, ignoreCase: true)
  private static let hostEnd = JSRegex(#"[/?#]"#)

  /// What the user typed in the address field, as a URL to load (`parseAddress`): `5173` / `:5173` →
  /// http://localhost:5173/ · `localhost:3000/x` → http://… · `example.com` → https://… . Anything but http(s) is
  /// refused with a reason.
  public static func parseAddress(_ input: String, lang: Lang) -> Address {
    let text = input.jsTrimmed
    if text.isEmpty { return .error(localized("输入地址或端口号", lang)) }
    if text.utf16.count > maxUrlLength { return .error(localized("地址太长", lang)) }
    if let port = portInput.exec(text), let digits = port[1] {
      let n = JSNumber.digits(digits)
      if n < 1 || n > 65535 { return .error(localized("端口号要在 1–65535 之间", lang)) }
      guard let url = WebURL.parse("http://localhost:\(n)\(port[2] ?? "")") else {
        return .error(localized("不是有效的地址", lang))
      }
      return .url(url.href)
    }
    if whitespace.test(text) { return .error(localized("地址里不能有空格", lang)) }
    let scheme = schemePrefix.test(text)
    // `localhost:3000` parses as scheme "localhost"; a real scheme is followed by `//` or is not host-like.
    if scheme && !hostLike.test(text) {
      guard isAllowedUrl(text), let url = WebURL.parse(text) else {
        return .error(localized("只能打开 http 或 https 地址", lang))
      }
      return .url(url.href)
    }
    let units = Array(text.utf16)
    let host = JSText.string(units[..<(hostEnd.firstMatch(units, from: 0)?.lowerBound ?? units.count)])
    let prefix = localHost.test(host) || plainHttpHost.test(host) ? "http" : "https"
    guard let url = WebURL.parse("\(prefix)://\(text)") else { return .error(localized("不是有效的地址", lang)) }
    return .url(url.href)
  }

  /// What the user typed in the panel's address field: an address as `parseAddress` reads it, else a web search for it.
  /// Searched: words with spaces, and one word that is no host of this machine and has no dot, port or path
  /// (`youtube`). A host outside ASCII is punycoded. An agent's `wavi browser open` keeps `parseAddress`.
  public static func addressOrSearch(_ input: String, lang: Lang) -> Address {
    let text = input.jsTrimmed
    let parsed = parseAddress(text, lang: lang)
    if text.isEmpty || text.utf16.count > maxUrlLength || portInput.test(text) { return parsed }
    let units = Array(text.utf16)
    let hostRange = units[..<(hostEnd.firstMatch(units, from: 0)?.lowerBound ?? units.count)]
    let host = JSText.string(hostRange)
    let spaced = whitespace.test(text)
    if schemePrefix.test(text) && !hostLike.test(text) && (!spaced || schemeSlashes.test(text)) { return parsed }
    let word =
      !host.contains(".") && !host.contains(":") && !localHost.test(host)
      && !(units.count > hostRange.count && units[hostRange.count] == UInt16(UInt8(ascii: "/"))
        && text.allSatisfy(\.isASCII))
    let search = Address.url("https://www.google.com/search?q=\(WebURL.encodeComponent(text))")
    if spaced || word { return search }
    // A top-level domain is written in one script: `node.js是什么` is words.
    let top = host.split(separator: ".").last ?? ""
    if top.contains(where: \.isASCII) && !top.allSatisfy(\.isASCII) { return search }
    if case .error = parsed, !text.allSatisfy(\.isASCII), let url = URL(string: "https://\(text)"),
      let address = WebURL.parse(url.absoluteString)
    {
      return .url(address.href)
    }
    return parsed
  }

  /// The address field's two parts: host (primary colour) and the rest (tertiary) (`splitUrl`). Not a URL → all host.
  public static func splitUrl(_ url: String) -> (host: String, path: String) {
    if url.isEmpty { return ("", "") }
    guard let parsed = WebURL.parse(url) else { return (url, "") }
    let rest = parsed.path + parsed.search + parsed.hash
    let scheme = parsed.scheme == "http" || parsed.scheme == "https" ? "" : "\(parsed.scheme)://"
    return (scheme + parsed.hostAndPort, rest == "/" ? "" : rest)
  }

  /// Which cookie jar a page uses (`PageScope`): this machine and the LAN per worktree, every other site shared.
  public enum PageScope: String, Sendable {
    case local
    case web
  }

  public static func pageScope(_ url: String) -> PageScope {
    guard let parsed = WebURL.parse(url) else { return .local }
    if parsed.scheme == fileScheme { return .local }
    return localHost.test(parsed.hostAndPort) || privateIPv4.test(parsed.hostname) ? .local : .web
  }

  public enum PopupDecision: String, Sendable {
    case sameView = "same-view"
    case window
    case newTab = "new-tab"
    case blocked
  }

  private static func sameOrigin(_ url: String, _ pageUrl: String) -> Bool {
    guard let a = WebURL.parse(url), let b = WebURL.parse(pageUrl) else { return false }
    return a.origin == b.origin
  }

  /// Where a `window.open` / `target=_blank` goes (`decidePopup`).
  public static func decidePopup(
    url: String, pageUrl: String, disposition: String?, lastInputAt: Double, lastExternalAt: Double, now: Double
  ) -> PopupDecision {
    let gesture = now - lastInputAt <= popupGestureMs
    let rested = now - lastExternalAt >= popupIntervalMs
    // Opened empty and given its address after (sign-in pages do, to keep the press that allows it): it needs the
    // window the page holds on to.
    if url.isEmpty || url == "about:blank" { return gesture && rested ? .window : .blocked }
    if !isAllowedUrl(url) { return .blocked }
    if isFileUrl(url) { return sameOrigin(url, pageUrl) ? .sameView : .blocked }
    if disposition == "new-window" && gesture && rested { return .window }
    if sameOrigin(url, pageUrl) { return .sameView }
    if let target = WebURL.parse(url), localHost.test(target.hostAndPort) { return .sameView }
    return gesture && rested ? .newTab : .blocked
  }

  /// An http(s) link's normalised URL, or nil (`openableUrl`, src/renderer/terminal/links.ts).
  public static func openableUrl(_ text: String) -> String? {
    let value = text.jsTrimmed
    if value.isEmpty || value.utf16.count > maxUrlLength || !isAllowedUrl(value) { return nil }
    return WebURL.parse(value)?.href
  }

  // MARK: - Worktree files (partition.ts, file-scheme.ts)

  /// The worktree's id: the hash in its data store and in its `wavi-file:` addresses (`worktreeKey`).
  public static func worktreeKey(_ worktree: String) -> String {
    SHA256.hash(data: Data(worktree.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16).description
  }

  public struct FileAddress: Equatable, Sendable {
    /// The worktree id (`worktreeKey`).
    public var id: String
    /// POSIX path relative to the worktree, decoded; "" for the root.
    public var path: String
  }

  private static let worktreeId = JSRegex(#"^[0-9a-f]{16}$"#)
  private static let badSegment = JSRegex(#"[/\\\0]"#)

  /// `wavi-file://<id>/<path>` → its parts; nil when it is not one or a segment is `..` / `.`, or holds `/`, `\` or
  /// NUL (`parseFileAddress`).
  public static func parseFileAddress(_ url: String) -> FileAddress? {
    guard let parsed = WebURL.parse(url), parsed.scheme == fileScheme, worktreeId.test(parsed.hostname) else {
      return nil
    }
    var segments: [String] = []
    for raw in parsed.path.jsSplit("/") where !raw.isEmpty {
      guard let segment = WebURL.decodeComponent(raw) else { return nil }
      if segment == ".." || segment == "." || badSegment.test(segment) { return nil }
      segments.append(segment)
    }
    return FileAddress(id: parsed.hostname, path: segments.joined(separator: "/"))
  }

  /// Whether `target` is `root` or below it; both real absolute paths (`isInside`).
  public static func isInside(root: String, target: String) -> Bool {
    target == root || target.hasPrefix(root.hasSuffix("/") ? root : root + "/")
  }

  /// A dotfile anywhere on the path (`.env`, `.git/config`): never served (`lookupFile`'s first rule).
  public static func hasDotSegment(_ path: String) -> Bool {
    path.jsSplit("/").contains { $0.hasPrefix(".") }
  }

  /// The real file (symlinks resolved, inside `realRoot`) is a dotfile or under one, as a symlink `a.txt -> .env`
  /// or `-> .git/config` makes it: not served either. Only the part below the root counts (the root itself may sit
  /// under `~/.tr`). Swift only: the TS `lookupFile` checks the requested path alone.
  public static func resolvesToDotfile(realRoot: String, real: String) -> Bool {
    guard isInside(root: realRoot, target: real) else { return true }
    return hasDotSegment(String(real.dropFirst(realRoot.count)))
  }

  private static let mime: [String: String] = [
    ".html": "text/html; charset=utf-8", ".htm": "text/html; charset=utf-8", ".css": "text/css; charset=utf-8",
    ".js": "text/javascript; charset=utf-8", ".mjs": "text/javascript; charset=utf-8",
    ".json": "application/json; charset=utf-8", ".svg": "image/svg+xml", ".png": "image/png", ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg", ".gif": "image/gif", ".webp": "image/webp", ".woff2": "font/woff2",
    ".txt": "text/plain; charset=utf-8", ".wasm": "application/wasm", ".ico": "image/x-icon", ".avif": "image/avif",
    ".mp4": "video/mp4", ".webm": "video/webm", ".mp3": "audio/mpeg", ".wav": "audio/wav", ".ogg": "audio/ogg",
    ".woff": "font/woff", ".ttf": "font/ttf", ".otf": "font/otf", ".xml": "application/xml; charset=utf-8",
    ".map": "application/json; charset=utf-8", ".pdf": "application/pdf", ".csv": "text/csv; charset=utf-8",
  ]

  /// The Content-Type of a served file (`mimeOf`).
  public static func mimeOf(_ path: String) -> String {
    mime[MarkdownModel.jsLowercased(NodePath.extname(path))] ?? "application/octet-stream"
  }

  public enum ByteRange: Equatable, Sendable {
    /// Inclusive end.
    case bytes(start: Int, end: Int)
    case unsatisfiable
  }

  private static let rangeHeader = JSRegex(#"^bytes=(\d*)-(\d*)$"#)

  /// A request's `Range` header against a file of `size` bytes (`parseRange`): nil for none or one not understood (serve
  /// it whole); one range only, `a-b`, `a-` and the suffix `-n`.
  public static func parseRange(_ header: String?, size: Int) -> ByteRange? {
    guard let header, !header.isEmpty, let m = rangeHeader.exec(header.jsTrimmed) else { return nil }
    let first = m[1] ?? ""
    let second = m[2] ?? ""
    if first.isEmpty && second.isEmpty { return nil }
    if first.isEmpty {
      let n = JSNumber.parse(second)
      return n == 0 || size == 0 ? .unsatisfiable : .bytes(start: max(0, size - clamp(n)), end: size - 1)
    }
    let start = JSNumber.parse(first)
    let end = second.isEmpty ? Double(size - 1) : min(JSNumber.parse(second), Double(size - 1))
    if start >= Double(size) || end < start { return .unsatisfiable }
    return .bytes(start: Int(start), end: Int(end))
  }

  private static func clamp(_ n: Double) -> Int { n >= Double(Int.max / 2) ? Int.max / 2 : Int(n) }

  /// Whether a `wavi-file:` request is its web view's main-frame load. WebKit names the page a request is for
  /// (`mainDocumentURL`): the request's own URL for a main-frame navigation. When it names none the request is not
  /// one, so it is refused rather than served.
  public static func isMainFrame(url: String, mainDocument: String?) -> Bool {
    mainDocument == url
  }

  /// Who may load a `wavi-file:` address (`fileRequestAllowed`): a top-level navigation always; anything else only
  /// from a page of the same worktree's own `wavi-file:` origin. `initiatorUrl` is the requesting page's URL.
  public static func fileRequestAllowed(mainFrame: Bool, url: String, initiatorUrl: String?) -> Bool {
    if mainFrame { return true }
    guard let target = parseFileAddress(url), let initiatorUrl, let initiator = parseFileAddress(initiatorUrl) else {
      return false
    }
    return initiator.id == target.id
  }

  // MARK: - Remembered pages (remembered.ts)

  /// A worktree's remembered pages. `url` is the current tab's address and `mobile` whether a device is on: the fields
  /// the Electron version reads and writes. The native app's tabs (PRD v1.359) are `tabs` with `current` the index of
  /// `url` in it, its device `device` and `landscape`.
  public struct RememberedPage: Equatable, Sendable {
    public var url: String
    public var viewport: Viewport?
    public var tabs: [String]
    public var current: Int

    public init(url: String, viewport: Viewport? = nil, tabs: [String]? = nil, current: Int = 0) {
      self.url = url
      self.viewport = viewport
      self.tabs = tabs ?? [url]
      self.current = tabs == nil ? 0 : current
    }

    /// Electron's phone toggle.
    public var mobile: Bool { viewport != nil }
  }

  /// Keeps only well-formed entries (absolute worktree → allowed URL), in order, at most `maxRemembered` (the newest)
  /// (`sanitizeRemembered`).
  public static func sanitizeRemembered(_ value: OrderedJSON?) -> [(worktree: String, page: RememberedPage)] {
    guard case .object(let object)? = value else { return [] }
    var result: [(worktree: String, page: RememberedPage)] = []
    for (worktree, raw) in object.entries {
      guard worktree.hasPrefix("/"), case .object = raw, let url = raw["url"]?.string,
        url.utf16.count <= maxUrlLength, isAllowedUrl(url)
      else { continue }
      result.removeAll { $0.worktree == worktree }
      // Electron's phone toggle without a device of the native app's is its 375-wide phone: the iPhone SE.
      let device = raw["device"]?.string.flatMap(Device.init(rawValue:)) ?? .iPhoneSE
      let viewport =
        raw["mobile"] == .bool(true) ? Viewport(device: device, landscape: raw["landscape"] == .bool(true)) : nil
      let tabs = rememberedTabs(raw, url: url)
      result.append(
        (worktree, RememberedPage(url: url, viewport: viewport, tabs: tabs?.tabs, current: tabs?.current ?? 0)))
    }
    return Array(result.suffix(maxRemembered))
  }

  /// At most this many tabs per worktree (PRD v1.359).
  public static let maxTabs = 10

  /// The tabs of an entry, with the current one's index: as written when `tabs[current]` is `url`, else (the Electron
  /// version wrote `url` last and dropped the tabs, or the entry is damaged) just `url`. Addresses that are not allowed
  /// are dropped.
  static func rememberedTabs(_ raw: OrderedJSON, url: String) -> (tabs: [String], current: Int)? {
    guard case .array(let list)? = raw["tabs"], case .number(let index)? = raw["current"] else { return nil }
    let tabs = list.compactMap { item -> String? in
      guard let tab = item.string, tab.utf16.count <= maxUrlLength, isAllowedUrl(tab) else { return nil }
      return tab
    }
    guard list.count == tabs.count, tabs.count <= maxTabs, index >= 0, index < Double(tabs.count),
      index == index.rounded(), tabs[Int(index)] == url
    else { return nil }
    return (tabs, Int(index))
  }
}
