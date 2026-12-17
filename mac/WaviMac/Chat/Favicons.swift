// The icons of the sites the agent's links name (PRD v1.351, Figma 159): a link is drawn after its site's own favicon,
// asked of that site alone (its /favicon.ico, else the icon its home page names on the same host), kept on disk per
// host. Only https links to public hosts are asked: an agent's link to localhost, a private address or a dot-less name
// is never fetched, redirects to another host are refused and a response stops at its size limit. A site that gives
// none (remembered for a week), or one still loading, shows the globe.
import AppKit
import Observation

@MainActor
@Observable
final class Favicons {
  static let shared = Favicons()

  /// Loaded icons by site (`host` or `host:port`); a site whose load failed maps to nil.
  private var icons: [String: NSImage?] = [:]
  @ObservationIgnored private var loading: Set<String> = []
  /// Sites waiting for a free slot: at most `slots` load at once.
  @ObservationIgnored private var queue: [(site: String, root: URL)] = []
  @ObservationIgnored private var running = 0
  private static let slots = 4
  /// Icons drawn at a size, rounded, by `site|size`: made once, not on every redraw.
  @ObservationIgnored private var drawn: [String: NSImage] = [:]

  /// `url`'s site icon rounded at `side` points, or nil (draw the globe) while it loads or when the site has none; in
  /// the dark theme a dark icon on a clear ground sits on a light tile, as Safari's favourites draw it. Reading it from
  /// a view's body redraws the view once the icon comes; the load starts outside the body.
  func icon(for url: URL, side: CGFloat, dark: Bool = false) -> NSImage? {
    guard let (site, root) = Self.site(of: url) else { return nil }
    guard let known = icons[site] else {
      if !loading.contains(site) {
        loading.insert(site)
        queue.append((site, root))
        Task { self.next() }
      }
      return nil
    }
    guard let icon = known else { return nil }
    let key = "\(site)|\(side)|\(dark)"
    if let image = drawn[key] { return image }
    let tile = dark && Self.isDark(icon)
    let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
      NSBezierPath(roundedRect: rect, xRadius: side * 0.2, yRadius: side * 0.2).addClip()
      if tile {
        NSColor.white.withAlphaComponent(0.9).setFill()
        rect.fill()
        icon.draw(in: rect.insetBy(dx: side * 0.12, dy: side * 0.12))
      } else {
        icon.draw(in: rect)
      }
      return true
    }
    drawn[key] = image
    return image
  }

  private func next() {
    while running < Self.slots, !queue.isEmpty {
      let (site, root) = queue.removeFirst()
      running += 1
      Task {
        let image = await Self.load(site: site, root: root)
        self.icons[site] = .some(image)
        self.running -= 1
        self.next()
      }
    }
  }

  /// Mostly dark where it is not clear: it would vanish on the dark transcript.
  private static func isDark(_ icon: NSImage) -> Bool {
    let n = 16
    guard
      let ctx = CGContext(
        data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let cg = icon.cgImage(forProposedRect: nil, context: nil, hints: nil), let pixels = ctx.data
    else { return false }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
    let p = pixels.bindMemory(to: UInt8.self, capacity: n * n * 4)
    var light = 0.0
    var weight = 0.0
    var clear = 0
    for i in 0..<(n * n) {
      let a = Double(p[i * 4 + 3]) / 255
      if a < 0.5 { clear += 1 }
      guard a > 0 else { continue }
      // Premultiplied: divide back by alpha.
      let r = Double(p[i * 4]) / 255 / a
      let g = Double(p[i * 4 + 1]) / 255 / a
      let b = Double(p[i * 4 + 2]) / 255 / a
      light += (0.2126 * r + 0.7152 * g + 0.0722 * b) * a
      weight += a
    }
    return clear > n * n / 8 && weight > 0 && light / weight < 0.35
  }

  /// The site a link names (`host`, `host:port` past the default) and its root URL; nil for a link not to ask about:
  /// not https, no host, a dot-less name, localhost, `.local`, or an address in a loopback, private or link-local range.
  nonisolated static func site(of url: URL) -> (String, URL)? {
    guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased(), host.contains("."),
      !host.hasSuffix(".local"), !host.hasSuffix(".localhost"), !host.hasSuffix(".internal"), !isPrivateAddress(host)
    else { return nil }
    let site = url.port.map { "\(host):\($0)" } ?? host
    guard let root = URL(string: "https://\(site)/") else { return nil }
    return (site, root)
  }

  /// IPv4 / IPv6 literals of loopback, private, link-local, CGNAT or unspecified ranges (any IPv6 literal, to be safe).
  nonisolated static func isPrivateAddress(_ host: String) -> Bool {
    if host.contains(":") || host.hasPrefix("[") { return true }
    let parts = host.split(separator: ".").compactMap { Int($0) }
    guard parts.count == 4, host.split(separator: ".").count == 4 else { return false }
    let (a, b) = (parts[0], parts[1])
    return a == 0 || a == 10 || a == 127 || (a == 169 && b == 254) || (a == 172 && (16...31).contains(b))
      || (a == 192 && b == 168) || (a == 100 && (64...127).contains(b)) || a >= 224
  }

  // MARK: - Loading (off the main actor)

  nonisolated private static let folder: URL? = {
    guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
    return caches.appending(path: Bundle.main.bundleIdentifier ?? "Wavi").appending(path: "Favicons")
  }()

  /// A site that had no icon is not asked again for a week.
  nonisolated private static let retryAfter: TimeInterval = 7 * 24 * 3600

  /// The site's icon from disk, else from the site (and kept on disk); nil when it has none.
  nonisolated private static func load(site: String, root: URL) async -> NSImage? {
    let name = site.replacingOccurrences(of: ":", with: "_")
    let file = folder?.appending(path: "\(name).png")
    let none = folder?.appending(path: "\(name).none")
    if let file, let image = NSImage(contentsOf: file) { return image }
    if let none, let at = (try? FileManager.default.attributesOfItem(atPath: none.path))?[.modificationDate] as? Date,
      Date().timeIntervalSince(at) < retryAfter
    {
      return nil
    }
    let image = await fetch(root: root)
    if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    if let image, let file, let tiff = image.tiffRepresentation,
      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    {
      try? png.write(to: file)
    } else if image == nil, let none {
      try? Data().write(to: none)
    }
    return image
  }

  /// The site's /favicon.ico, else the first icon on the same host that its home page links.
  nonisolated private static func fetch(root: URL) async -> NSImage? {
    if let image = await image(at: root.appending(path: "favicon.ico")) { return image }
    guard let page = await data(at: root, limit: 256 * 1024), let html = String(data: page, encoding: .utf8) else {
      return nil
    }
    for href in iconLinks(html) {
      guard let url = URL(string: href, relativeTo: root)?.absoluteURL, url.host() == root.host(),
        url.port == root.port, url.scheme == "https"
      else { continue }
      if let image = await image(at: url) { return image }
    }
    return nil
  }

  nonisolated private static func image(at url: URL) async -> NSImage? {
    guard let data = await data(at: url, limit: 512 * 1024), data.first != UInt8(ascii: "<"),
      let image = NSImage(data: data), image.isValid, image.size.width > 0
    else { return nil }
    return image
  }

  nonisolated private static let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 6
    config.timeoutIntervalForResource = 10
    config.httpCookieAcceptPolicy = .never
    config.httpShouldSetCookies = false
    config.urlCache = nil
    return URLSession(configuration: config, delegate: SameHost(), delegateQueue: nil)
  }()

  /// The body of a 2xx answer, read until `limit` bytes (nil past it).
  nonisolated private static func data(at url: URL, limit: Int) async -> Data? {
    guard let (bytes, response) = try? await session.bytes(from: url),
      let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
      http.expectedContentLength <= Int64(limit)
    else { return nil }
    var data = Data()
    do {
      for try await byte in bytes {
        data.append(byte)
        if data.count > limit { return nil }
      }
    } catch {
      return nil
    }
    return data.isEmpty ? nil : data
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

/// Follows a redirect only to the same https host and port.
private final class SameHost: NSObject, URLSessionTaskDelegate, Sendable {
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? {
    guard let from = task.originalRequest?.url, let to = request.url, to.scheme == "https", to.host() == from.host(),
      to.port == from.port
    else { return nil }
    return request
  }
}
