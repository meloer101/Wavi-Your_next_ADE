// The icons of the sites the agent's links name (PRD v1.351, Figma 159): a link is drawn after its site's own favicon,
// asked of that site alone (its /favicon.ico, else the icon its home page names), kept on disk per host. A site that
// gives none, a host that is not http(s), or one still loading shows the globe.
import AppKit
import Observation

@MainActor
@Observable
final class Favicons {
  static let shared = Favicons()

  /// Loaded icons by host; a host whose load failed maps to nil.
  private var icons: [String: NSImage?] = [:]
  @ObservationIgnored private var loading: Set<String> = []
  @ObservationIgnored private let folder: URL? = {
    guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
    return caches.appending(path: Bundle.main.bundleIdentifier ?? "Wavi").appending(path: "Favicons")
  }()

  /// `url`'s site icon, or nil (draw the globe) while it loads or when the site has none. Reading it from a view's body
  /// redraws the view once the icon comes; the load starts outside the body.
  func icon(for url: URL) -> NSImage? {
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
      let host = url.host()?.lowercased(), !host.isEmpty
    else { return nil }
    if let known = icons[host] { return known }
    if !loading.contains(host) {
      loading.insert(host)
      Task { await load(host: host, scheme: scheme) }
    }
    return nil
  }

  private func load(host: String, scheme: String) async {
    let file = folder?.appending(path: "\(host).png")
    if let file, let image = NSImage(contentsOf: file) {
      icons[host] = image
      return
    }
    let image = await Self.fetch(host: host, scheme: scheme)
    icons[host] = image
    if let image, let file, let folder {
      try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
        try? png.write(to: file)
      }
    }
  }

  // MARK: - Fetching (off the main actor)

  private static let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 6
    config.httpCookieAcceptPolicy = .never
    config.httpShouldSetCookies = false
    return URLSession(configuration: config)
  }()

  /// The site's /favicon.ico, else the first icon its home page links.
  nonisolated private static func fetch(host: String, scheme: String) async -> NSImage? {
    guard let root = URL(string: "\(scheme)://\(host)/") else { return nil }
    if let image = await image(at: root.appending(path: "favicon.ico")) { return image }
    guard let page = await data(at: root, limit: 256 * 1024), let html = String(data: page, encoding: .utf8) else {
      return nil
    }
    for href in iconLinks(html) {
      if let url = URL(string: href, relativeTo: root)?.absoluteURL, let image = await image(at: url) { return image }
    }
    return nil
  }

  nonisolated private static func image(at url: URL) async -> NSImage? {
    guard let data = await data(at: url, limit: 512 * 1024), let image = NSImage(data: data), image.isValid,
      image.size.width > 0
    else { return nil }
    return image
  }

  nonisolated private static func data(at url: URL, limit: Int) async -> Data? {
    guard let (data, response) = try? await session.data(from: url),
      let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), !data.isEmpty, data.count <= limit
    else { return nil }
    return data
  }

  /// The `href`s of a page's `<link rel="… icon …">` tags, in order.
  nonisolated static func iconLinks(_ html: String) -> [String] {
    html.matches(of: /<link\b[^>]*>/.ignoresCase()).compactMap { match -> String? in
      let tag = String(match.output)
      guard let rel = attribute("rel", in: tag), rel.lowercased().split(separator: " ").contains("icon") else {
        return nil
      }
      return attribute("href", in: tag)
    }
  }

  nonisolated private static func attribute(_ name: String, in tag: String) -> String? {
    let pattern = try? Regex("\\b\(name)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))").ignoresCase()
    guard let pattern, let match = tag.firstMatch(of: pattern) else { return nil }
    for i in [2, 3, 4] {
      if let value = match.output[i].substring { return String(value) }
    }
    return nil
  }
}
