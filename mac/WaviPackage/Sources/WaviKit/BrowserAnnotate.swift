// 标注 (PRD F17 v1.301), the pure parts: what the page script reports about an element turned into a selector, a label
// and a source location (src/main/browser/annotate.ts), the annotation list's geometry and the text 「发给 …」 puts in
// the session's input line (src/renderer/panels/browser/annotate/model.ts). Page text is untrusted: cut and stripped of
// control characters here, since this is where it joins the user's own words. Replayed against
// Vectors/browser-agent.json (src/main/browser/browser-agent.vectors.test.ts).
import Foundation

public enum BrowserAnnotate {
  public static let maxAnnotations = 20
  public static let maxNote = 300
  /// ⇧ adds elements to one annotation (PRD v1.364): at most this many in all.
  public static let maxElements = 10
  /// A drag smaller than this is a click, not a region.
  public static let minRegion = 6.0
  /// The newest annotated screenshots kept per session.
  public static let keepShots = 50

  public struct Box: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
      self.x = x
      self.y = y
      self.width = width
      self.height = height
    }
  }

  /// One level of the element's ancestry as the page script reports it (the element first).
  public struct Level: Equatable, Sendable {
    public var tag: String
    public var id: String
    public var classes: [String]
    /// 1-based position among the siblings with this tag, and how many there are.
    public var nth: Int
    public var same: Int

    public init(tag: String, id: String, classes: [String], nth: Int, same: Int) {
      self.tag = tag
      self.id = id
      self.classes = classes
      self.nth = nth
      self.same = same
    }
  }

  /// What the app knew about an annotated element (`AnnotateElement`).
  public struct Element: Equatable, Sendable {
    /// `#id`, else up to four `tag.class:nth-of-type(n)` levels.
    public var selector: String
    /// `tag.class` (first class, else `tag#id`, else `tag`).
    public var label: String
    /// Border box in CSS px, from the page's top-left.
    public var box: Box
    /// Visible text, at most 80 characters.
    public var text: String
    /// React component name and `file:line`, when the page is a React development build that exposes them.
    public var component: String?
    public var source: String?

    public init(selector: String, label: String, box: Box, text: String, component: String?, source: String?) {
      self.selector = selector
      self.label = label
      self.box = box
      self.text = text
      self.component = component
      self.source = source
    }
  }

  public enum Kind: String, Sendable { case element, region }

  public struct Annotation: Equatable, Sendable, Identifiable {
    /// Stable while it lives; its number is its place in the list.
    public var id: Int
    public var kind: Kind
    /// CSS px from the page's top-left.
    public var box: Box
    public var note: String
    /// What the app knew about the element; nil for a region.
    public var element: Element?
    /// The elements ⇧ added to it after the first (PRD v1.364): one number, one note.
    public var others: [Element] = []

    public init(id: Int, kind: Kind, box: Box, note: String, element: Element?, others: [Element] = []) {
      self.id = id
      self.kind = kind
      self.box = box
      self.note = note
      self.element = element
      self.others = others
    }

    /// Every frame of it: its box, then the boxes of the elements ⇧ added.
    public var boxes: [Box] { [box] + others.map(\.box) }

    /// The box around all its frames; with several, the count's line under them is in it too (the note box goes
    /// below that).
    public var outline: Box {
      let all = boxes
      let left = all.map(\.x).min() ?? box.x
      let top = all.map(\.y).min() ?? box.y
      let right = all.map { $0.x + $0.width }.max() ?? box.x + box.width
      let bottom = all.map { $0.y + $0.height }.max() ?? box.y + box.height
      return Box(x: left, y: top, width: right - left, height: bottom - top + (all.count > 1 ? 20 : 0))
    }

    /// `element` added with ⇧: not again when it is in already (the same selector and box), nor past `maxElements`.
    public func adding(_ element: Element) -> Annotation? {
      guard kind == .element, boxes.count < BrowserAnnotate.maxElements else { return nil }
      let known = ([self.element].compactMap { $0 } + others).contains {
        $0.selector == element.selector && $0.box == element.box
      }
      guard !known else { return nil }
      var next = self
      next.others.append(element)
      return next
    }
  }

  // MARK: - the element (annotate.ts)

  private static let ident = JSRegex(#"^[A-Za-z_-][\w-]*$"#)
  private static let maxSegment = 60

  /// `value.replace(/[^\w-]/g, (c) => '\\' + c)`, per UTF-16 unit as JavaScript does without the u flag.
  static func escapeIdent(_ value: String) -> String {
    var out: [UInt16] = []
    for unit in value.utf16 {
      let word =
        (0x30...0x39).contains(unit) || (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit)
        || unit == 0x5F || unit == 0x2D
      if !word { out.append(0x5C) }
      out.append(unit)
    }
    return JSText.string(out)
  }

  private static func tagOf(_ level: Level) -> String {
    String(
      BrowserAgent.cleanPageText(level.tag, 30).lowercased().unicodeScalars.filter {
        ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-"
      })
  }

  private static func usable(_ cls: String) -> Bool { ident.test(cls) && cls.utf16.count <= maxSegment }

  /// `#id`, else `tag.c1.c2:nth-of-type(n)` per level up to the first level with an id, root first (`buildSelector`).
  public static func buildSelector(_ chain: [Level]) -> String {
    var parts: [String] = []
    for level in chain.prefix(4) {
      let tag = tagOf(level)
      if tag.isEmpty { break }
      if !level.id.isEmpty {
        parts.insert("#\(escapeIdent(BrowserAgent.cleanPageText(level.id, maxSegment)))", at: 0)
        break
      }
      let classes = level.classes.filter(usable).prefix(2)
      parts.insert(
        tag + classes.map { ".\($0)" }.joined() + (level.same > 1 ? ":nth-of-type(\(level.nth))" : ""), at: 0)
    }
    return parts.joined(separator: " > ")
  }

  /// `tag.class` of the element itself: its first class, else `tag#id`, else `tag` (`buildLabel`).
  public static func buildLabel(_ level: Level) -> String {
    let tag = tagOf(level).isEmpty ? "element" : tagOf(level)
    if let cls = level.classes.first(where: usable) { return "\(tag).\(cls)" }
    return level.id.isEmpty ? tag : "\(tag)#\(escapeIdent(BrowserAgent.cleanPageText(level.id, maxSegment)))"
  }

  /// A file name from the page's source map, relative to the worktree when inside it (`sourceOf`).
  public static func sourceOf(file: String, line: Double, worktree: String) -> String? {
    if file.isEmpty { return nil }
    let root = worktree.hasSuffix("/") ? worktree : worktree + "/"
    let shown = file.hasPrefix(root) ? String(file.dropFirst(root.count)) : file
    let clean = BrowserAgent.cleanPageText(shown, 200)
    if clean.isEmpty { return nil }
    return line == line.rounded() && line > 0 ? "\(clean):\(BrowserAgent.jsNumber(line))" : clean
  }

  // MARK: - geometry (model.ts)

  /// The number as ①–⑳ (the cap is 20); `(21)` past that.
  public static func circled(_ n: Int) -> String {
    guard (1...20).contains(n), let scalar = Unicode.Scalar(0x2460 + n - 1) else { return "(\(n))" }
    return String(scalar)
  }

  /// A pointer position as a point of the page, the screenshot drawn from the canvas's top-left; nil outside it.
  public static func pagePoint(
    client: (x: Double, y: Double), canvas: (left: Double, top: Double), page: (width: Double, height: Double)
  ) -> (x: Double, y: Double)? {
    let x = client.x - canvas.left
    let y = client.y - canvas.top
    return x >= 0 && y >= 0 && x <= page.width && y <= page.height ? (x, y) : nil
  }

  /// The number's dot: 8 px up and left of the frame's corner, kept inside the page.
  /// Whether (x, y) is inside the box, edges included.
  public static func contains(_ box: Box, _ x: Double, _ y: Double) -> Bool {
    x >= box.x && x <= box.x + box.width && y >= box.y && y <= box.y + box.height
  }

  public static func dotPosition(_ box: Box) -> (left: Double, top: Double) {
    (Swift.max(0, box.x - 8), Swift.max(0, box.y - 8))
  }

  /// `button.choose-plan · 172×36` — the hover label of an element.
  public static func elementLabel(_ element: Element) -> String {
    "\(element.label) · \(BrowserAgent.jsNumber(element.box.width))×\(BrowserAgent.jsNumber(element.box.height))"
  }

  /// JavaScript's `Math.round`: halves up.
  public static func jsRound(_ v: Double) -> Double { (v + 0.5).rounded(.down) }

  /// The rectangle dragged from `a` to `b`, kept inside the page; nil when it is too small to be a region.
  public static func regionBox(
    _ a: (x: Double, y: Double), _ b: (x: Double, y: Double), page: (width: Double, height: Double)
  ) -> Box? {
    func clampX(_ v: Double) -> Double { Swift.min(page.width, Swift.max(0, v)) }
    func clampY(_ v: Double) -> Double { Swift.min(page.height, Swift.max(0, v)) }
    let x1 = clampX(Swift.min(a.x, b.x))
    let x2 = clampX(Swift.max(a.x, b.x))
    let y1 = clampY(Swift.min(a.y, b.y))
    let y2 = clampY(Swift.max(a.y, b.y))
    let width = jsRound(x2 - x1)
    let height = jsRound(y2 - y1)
    if width < minRegion || height < minRegion { return nil }
    return Box(x: jsRound(x1), y: jsRound(y1), width: width, height: height)
  }

  /// Where the hover label sits: above the frame, below it when the frame is at the top edge.
  public static func labelPlacement(_ box: Box) -> (top: Double, left: Double) {
    (box.y >= 24 ? box.y - 24 : box.y + box.height + 4, Swift.max(0, box.x + 2))
  }

  /// The note box under the frame (above it, anchored by its bottom edge, near the page's bottom), inside the page.
  public static func popoverPlacement(
    _ box: Box, page: (width: Double, height: Double), size: (width: Double, height: Double)
  ) -> (left: Double, top: Double?, bottom: Double?) {
    let below = box.y + box.height + 8
    let left = Swift.min(Swift.max(0, box.x), Swift.max(0, page.width - size.width))
    return below + size.height <= page.height
      ? (left, below, nil) : (left, nil, Swift.max(0, page.height - (box.y - 8)))
  }

  // MARK: - the text (model.ts formatAnnotations)

  private static func len(_ value: String) -> Int { value.unicodeScalars.count }

  private static func cut(_ value: String, _ count: Int) -> String {
    var out = String.UnicodeScalarView()
    out.append(contentsOf: value.unicodeScalars.prefix(Swift.max(0, count)))
    return String(out)
  }

  private static func fullBlock(_ a: Annotation, mark: String, words w: BrowserAgent.Words) -> [String] {
    let size = "\(BrowserAgent.jsNumber(a.box.width))×\(BrowserAgent.jsNumber(a.box.height))"
    var lines: [String] = []
    if a.kind == .region || a.element == nil {
      lines.append(w.annotationRegion(mark, a.box.x, a.box.y, size))
    } else if let element = a.element {
      lines.append(
        w.annotationElement(
          mark, BrowserAgent.cleanPageText(element.selector, 120), BrowserAgent.cleanPageText(element.text, 80), size))
    }
    func componentLine(_ element: Element?) {
      guard let component = element?.component, !component.isEmpty else { return }
      let source = element?.source.map { BrowserAgent.cleanPageText($0, 120) } ?? ""
      lines.append("   <\(BrowserAgent.cleanPageText(component, 60))>\(source.isEmpty ? "" : " \(source)")")
    }
    componentLine(a.element)
    // The elements ⇧ added (PRD v1.364): one line each under the first, `+` in place of the number.
    for other in a.others {
      let otherSize = "\(BrowserAgent.jsNumber(other.box.width))×\(BrowserAgent.jsNumber(other.box.height))"
      lines.append(
        w.annotationElement(
          "   +", BrowserAgent.cleanPageText(other.selector, 120), BrowserAgent.cleanPageText(other.text, 80),
          otherSize))
      componentLine(other)
    }
    let note = BrowserAgent.cleanPageText(a.note, maxNote)
    if !note.isEmpty { lines.append(w.annotationNote(note)) }
    return lines
  }

  /// What 「发给 …」 puts in the session's input line (never submitted), in the shape of Figma 132E: the page-content line,
  /// the screenshot path, a blank line, then ① … per annotation. At most `maxAgentText` code points: once a full block
  /// no longer fits, that annotation and the ones after it keep their number and note, the note cut to what is left; a
  /// number is never dropped.
  public static func formatAnnotations(url: String, path: String, items: [Annotation], lang: Lang) -> String {
    let w = BrowserAgent.Words.of(lang)
    let maxText = BrowserAgent.maxAgentText
    var lines = [
      PullRequests.waviTextMark(lang) + w.annotationsHead(BrowserAgent.cleanPageText(url, 200)),
      w.annotationsShot(BrowserAgent.cleanPageText(path, 200)), "",
    ]
    var used = len(lines.joined(separator: "\n"))
    let marks = items.indices.map { circled($0 + 1) }
    // What the numbers of the annotations from i on need at the least: a line each.
    func reserve(_ from: Int) -> Int { marks.dropFirst(from).reduce(0) { $0 + 1 + len($1) } }
    var compact = false
    for (i, a) in items.enumerated() {
      let after = reserve(i + 1)
      if !compact {
        let block = fullBlock(a, mark: marks[i], words: w)
        let cost = block.reduce(0) { $0 + 1 + len($1) }
        if used + cost + after <= maxText {
          lines += block
          used += cost
          continue
        }
        compact = true
      }
      let note = BrowserAgent.cleanPageText(a.note, maxNote)
      let room = maxText - used - after - 1 - len(marks[i])
      var line = marks[i]
      if !note.isEmpty && room >= 2 { line += " " + (len(note) + 1 <= room ? note : cut(note, room - 2) + "…") }
      lines.append(line)
      used += 1 + len(line)
    }
    return lines.joined(separator: "\n")
  }
}
