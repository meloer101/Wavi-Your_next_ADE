// 标注 (PRD F17 v1.301, Figma 145C; src/renderer/panels/browser/annotate/Annotate.tsx, burn.ts, send.ts and
// src/main/browser/annotate.ts): the layer over the frozen screenshot of the page, and the bar that replaces the console
// row while it is on. 元素: hover frames the element under the pointer (the page answers, BrowserScripts.elementAt), a
// click selects it; ⇧-click adds the element to the open annotation (else the last element one), one number and one
// note for all (PRD v1.364, Figma 166A); ↑ / ↓ while hovering move the frame out to the parent and back (166B).
// 框选: drag a dashed rectangle. Each annotation gets a number; a note box (删除 · 加入 ↵) opens after
// the click and again from the number. Frames and numbers are black and white only. 「发给 <agent>」 burns the numbers
// into the screenshot, writes it to /private/tmp/wavi-shots/<session>/ and puts the text (WaviKit
// BrowserAnnotate.formatAnnotations) in the session's input line, never sent.
import AppKit
import SwiftUI
import WaviKit
import WebKit

/// The page as it was when 标注 started: what the layer draws on and what is burned and sent.
struct PageShot {
  let image: NSImage
  /// The view's size in points when it was taken; the layer's boxes are in these points (CSS px times the page zoom).
  let size: CGSize
  /// The page zoom when it was taken (a device's, PRD v1.359): the text for the agent is in CSS px.
  var zoom = 1.0
}

enum BrowserAnnotateTool { case element, region }

/// The element under a point of the page (`elementAt`, annotate.ts): nil when there is none.
@MainActor
enum BrowserAnnotateQuery {
  /// How long a hover question may take; a page that does not answer (its script is stuck) gives no element.
  static let answerMs = 2000

  static func element(_ view: WKWebView, at point: CGPoint, worktree: String) async -> BrowserAnnotate.Element? {
    await levelled(view, at: point, up: 0, worktree: worktree)?.element
  }

  /// The element under the point, `up` levels out (↑ while hovering, PRD v1.364), and how many levels it went.
  static func levelled(_ view: WKWebView, at point: CGPoint, up: Int, worktree: String) async
    -> (element: BrowserAnnotate.Element, depth: Int)?
  {
    // The layer is in the view's points, the page in CSS px: they differ by the phone viewport's page zoom.
    let zoom = view.pageZoom
    guard
      let raw = try? await PageCall.script(
        view, BrowserScripts.elementAt, ["x": point.x / zoom, "y": point.y / zoom, "up": up], world: .page,
        ms: answerMs
      ).value,
      let facts = raw as? [String: Any], let chainRaw = facts["chain"] as? [[String: Any]], !chainRaw.isEmpty,
      let boxRaw = facts["box"] as? [String: Any]
    else { return nil }
    let chain = chainRaw.prefix(4).map { level in
      BrowserAnnotate.Level(
        tag: level["tag"] as? String ?? "", id: level["id"] as? String ?? "",
        classes: (level["classes"] as? [Any] ?? []).compactMap { $0 as? String },
        nth: (level["nth"] as? NSNumber)?.intValue ?? 0, same: (level["same"] as? NSNumber)?.intValue ?? 0)
    }
    let number = { (key: String) in ((boxRaw[key] as? NSNumber)?.doubleValue ?? 0) * zoom }
    // annotate.ts boxOf: the corner rounded, the size rounded from the edges.
    let x = number("x")
    let y = number("y")
    let width = BrowserAnnotate.jsRound(number("width"))
    let height = BrowserAnnotate.jsRound(number("height"))
    guard width > 0, height > 0 else { return nil }
    let component = facts["component"] as? String ?? ""
    let file = facts["file"] as? String ?? ""
    let line = (facts["line"] as? NSNumber)?.doubleValue ?? 0
    let cleanComponent = BrowserAgent.cleanPageText(component, 60)
    let depth = (facts["depth"] as? NSNumber)?.intValue ?? 0
    let element = BrowserAnnotate.Element(
      selector: BrowserAnnotate.buildSelector(chain), label: BrowserAnnotate.buildLabel(chain[0]),
      box: BrowserAnnotate.Box(
        x: BrowserAnnotate.jsRound(x), y: BrowserAnnotate.jsRound(y), width: width, height: height),
      text: BrowserAgent.cleanPageText(facts["text"] as? String, 80),
      component: component.isEmpty || cleanComponent.isEmpty ? nil : cleanComponent,
      source: component.isEmpty ? nil : BrowserAnnotate.sourceOf(file: file, line: line, worktree: worktree))
    return (element, depth)
  }
}

/// The layer over the screenshot: the hover frame and label, the annotations' frames and numbers, the drag, the note.
struct AnnotateLayer: View {
  let worktree: String
  let tool: BrowserAnnotateTool
  let shot: PageShot
  let webView: WKWebView?
  @Environment(BrowserPages.self) private var pages
  @State private var hover: BrowserAnnotate.Element?
  @State private var drag: (from: CGPoint, to: CGPoint)?
  @State private var openId: Int?
  @State private var asking = false
  @State private var waiting: CGPoint?
  /// Where the pointer is, and how many levels out of the element under it the hover frame is (↑ / ↓).
  @State private var point: CGPoint?
  @State private var level = 0
  @FocusState private var keys: Bool

  private var list: [BrowserAnnotate.Annotation] { pages.annotations[worktree] ?? [] }
  private var page: (width: Double, height: Double) { (shot.size.width, shot.size.height) }

  var body: some View {
    ZStack(alignment: .topLeading) {
      Image(nsImage: shot.image)
        .resizable()
        .frame(width: shot.size.width, height: shot.size.height)
      if tool == .element, let hover {
        AnnotateFrame(box: hover.box, dashed: false)
        let place = BrowserAnnotate.labelPlacement(hover.box)
        Text(verbatim: BrowserAnnotate.elementLabel(hover))
          .font(.system(size: 10, weight: .medium))
          .foregroundStyle(.white)
          .padding(.horizontal, 5)
          .frame(height: 16)
          .background(Color.black, in: .rect(cornerRadius: 3))
          .fixedSize()
          .offset(x: place.left, y: place.top)
          .allowsHitTesting(false)
      }
      if let drag,
        let box = BrowserAnnotate.regionBox(
          (drag.from.x, drag.from.y), (drag.to.x, drag.to.y), page: page)
      {
        AnnotateFrame(box: box, dashed: true)
      }
      ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
        // Every element of it is framed and carries its number; several are counted under the last.
        ForEach(Array(item.boxes.enumerated()), id: \.offset) { _, box in
          AnnotateFrame(box: box, dashed: item.kind == .region)
          let dot = BrowserAnnotate.dotPosition(box)
          AnnotateNumber(number: index + 1)
            .offset(x: dot.left - 1, y: dot.top - 1)
            .onTapGesture { openId = item.id }
            .accessibilityLabel(Text("标注 \(index + 1)"))
            .accessibilityAddTraits(.isButton)
        }
        if item.boxes.count > 1 {
          // Under all its frames (the outline's last 20 points).
          let outline = item.outline
          Text("\(index + 1) · \(item.boxes.count) 个元素")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(Color.black, in: .rect(cornerRadius: 3))
            .fixedSize()
            .offset(x: max(0, outline.x + 2), y: outline.y + outline.height - 16)
            .allowsHitTesting(false)
        }
      }
      if let openId, let item = list.first(where: { $0.id == openId }) {
        let size = (width: 248.0, height: 74.0)
        let place = BrowserAnnotate.popoverPlacement(item.outline, page: page, size: size)
        NoteBox(
          note: item.note,
          remove: {
            pages.setAnnotations(worktree, list.filter { $0.id != openId })
            self.openId = nil
          },
          add: { note in
            pages.setAnnotations(
              worktree, list.map { $0.id == openId ? with($0, note: note) : $0 })
            self.openId = nil
          }
        )
        .frame(width: size.width)
        .offset(x: place.left, y: place.top ?? max(0, page.height - (place.bottom ?? 0) - size.height))
      }
    }
    .frame(width: shot.size.width, height: shot.size.height, alignment: .topLeading)
    .contentShape(.rect)
    .onContinuousHover(coordinateSpace: .local) { phase in
      guard tool == .element else { return }
      switch phase {
      case .active(let at):
        if at != point { level = 0 }
        point = at
        ask(at)
      case .ended:
        hover = nil
        point = nil
      }
    }
    .gesture(gesture)
    // ↑ / ↓: the hover frame one level out or back in (PRD v1.364).
    .focusable()
    .focusEffectDisabled()
    .focused($keys)
    .onKeyPress(.upArrow) { step(1) }
    .onKeyPress(.downArrow) { step(-1) }
    .onAppear { keys = true }
    .onChange(of: tool) { _, _ in
      hover = nil
      level = 0
    }
    .onChange(of: openId) { _, open in if open == nil { keys = true } }
    #if DEBUG
      .onAppear { if let id = BrowserAgentCheck.openNote { openId = id } }
    #endif
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text("标注"))
  }

  private var gesture: some Gesture {
    DragGesture(minimumDistance: 0, coordinateSpace: .local)
      .onChanged { value in
        guard tool == .region, openId == nil else { return }
        drag = (value.startLocation, value.location)
      }
      .onEnded { value in
        defer { drag = nil }
        // ⇧ in 元素: one more element for the open annotation, else for the last element one.
        if tool == .element, NSEvent.modifierFlags.contains(.shift),
          let target = list.first(where: { $0.id == openId && $0.kind == .element })?.id
            ?? list.last(where: { $0.kind == .element })?.id
        {
          Task { @MainActor in
            guard let found = await picked(at: value.location) else { return }
            addTo(target, found)
          }
          return
        }
        if openId != nil {
          openId = nil
          return
        }
        guard list.count < BrowserAnnotate.maxAnnotations else { return }
        switch tool {
        case .region:
          guard
            let box = BrowserAnnotate.regionBox(
              (value.startLocation.x, value.startLocation.y), (value.location.x, value.location.y), page: page)
          else { return }
          add(.region, box: box, element: nil)
        case .element:
          Task { @MainActor in
            guard let found = await picked(at: value.location) else { return }
            add(.element, box: found.box, element: found)
          }
        }
      }
  }

  private func add(_ kind: BrowserAnnotate.Kind, box: BrowserAnnotate.Box, element: BrowserAnnotate.Element?) {
    let id = (list.map(\.id).max() ?? 0) + 1
    pages.setAnnotations(
      worktree, list + [BrowserAnnotate.Annotation(id: id, kind: kind, box: box, note: "", element: element)])
    openId = id
    hover = nil
  }

  /// The element a click takes: the hover frame's (at its level) when the click is in it and no newer question is out,
  /// else the one under the point.
  private func picked(at location: CGPoint) async -> BrowserAnnotate.Element? {
    if !asking, let hover, BrowserAnnotate.contains(hover.box, location.x, location.y) { return hover }
    guard let webView else { return nil }
    return await BrowserAnnotateQuery.element(webView, at: location, worktree: worktree)
  }

  private func addTo(_ id: Int, _ element: BrowserAnnotate.Element) {
    guard let item = list.first(where: { $0.id == id }), let next = item.adding(element) else { return }
    pages.setAnnotations(worktree, list.map { $0.id == id ? next : $0 })
    openId = id
  }

  private func step(_ delta: Int) -> KeyPress.Result {
    guard tool == .element, let point, delta > 0 || level > 0 else { return .ignored }
    level = max(0, level + delta)
    ask(point)
    return .handled
  }

  private func with(_ item: BrowserAnnotate.Annotation, note: String) -> BrowserAnnotate.Annotation {
    var next = item
    next.note = String(note.prefix(BrowserAnnotate.maxNote))
    return next
  }

  /// One hover question in flight; the newest point waits and replaces any older one (`latestWins`).
  private func ask(_ point: CGPoint) {
    guard BrowserAnnotate.pagePoint(client: (point.x, point.y), canvas: (0, 0), page: page) != nil else {
      hover = nil
      return
    }
    if asking {
      waiting = point
      return
    }
    asking = true
    Task { @MainActor in
      var next: CGPoint? = point
      while let current = next {
        var found: BrowserAnnotate.Element?
        let asked = level
        if let webView,
          let levelled = await BrowserAnnotateQuery.levelled(webView, at: current, up: asked, worktree: worktree)
        {
          found = levelled.element
          // At the root ↑ goes no further: the level is what the page could give (unless ↑ / ↓ moved it meanwhile).
          if levelled.depth < asked && level == asked { level = levelled.depth }
        }
        hover = found
        next = waiting
        waiting = nil
      }
      asking = false
    }
  }
}

/// A frame: white outer line, black inner line (dashed for a region), nothing inside (Figma 145C).
private struct AnnotateFrame: View {
  let box: BrowserAnnotate.Box
  let dashed: Bool

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 4)
    ZStack {
      shape.stroke(Color.white, lineWidth: 3)
      shape.stroke(Color.black, style: StrokeStyle(lineWidth: 1.5, dash: dashed ? [5, 3] : []))
    }
    .frame(width: box.width, height: box.height)
    .offset(x: box.x, y: box.y)
    .allowsHitTesting(false)
  }
}

/// The number: a black dot with a white ring and a white figure.
private struct AnnotateNumber: View {
  let number: Int

  var body: some View {
    Text(verbatim: "\(number)")
      .font(.system(size: 10, weight: .semibold))
      .foregroundStyle(.white)
      .frame(width: 18, height: 18)
      .background(Circle().fill(Color.black))
      .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
      .contentShape(Circle())
  }
}

/// The note box under an annotation: the note (grows with its text) and 删除 · 加入 ↵.
private struct NoteBox: View {
  let note: String
  let remove: () -> Void
  let add: (String) -> Void
  @State private var draft = ""
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      TextField(text: $draft, prompt: Text("说明（可不写）"), axis: .vertical) { Text("说明（可不写）") }
        .textFieldStyle(.plain)
        .lineLimit(1...6)
        .font(.callout)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
        .focused($focused)
        .onSubmit { add(draft) }
      HStack {
        Button("删除", action: remove)
          .buttonStyle(.stateQuiet)
          .foregroundStyle(.secondary)
        Spacer(minLength: 0)
        Button {
          add(draft)
        } label: {
          Text("加入 ↵")
        }
        .buttonStyle(.stateQuiet)
        .keyboardShortcut(.return, modifiers: [])
      }
      .font(.caption)
    }
    .padding(10)
    .background(.background, in: .rect(cornerRadius: 10))
    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator, lineWidth: 1))
    .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
    .onAppear {
      draft = note
      focused = true
    }
  }
}

/// The bar while 标注 is on (Figma 145C): 元素 · 框选, then 清除 and 「发给 <agent>」, the view's one filled button.
struct AnnotateBar: View {
  @Binding var tool: BrowserAnnotateTool
  let count: Int
  let sendLabel: String
  let busy: Bool
  let clear: () -> Void
  let send: () -> Void

  var body: some View {
    HStack(spacing: 4) {
      toolButton(.element, "元素", symbol: "cursorarrow")
        .help(Text("单击选中；⇧ 单击加到同一条标注；↑ ↓ 换外层或里层"))
      toolButton(.region, "框选", symbol: "rectangle.dashed")
      Spacer(minLength: 4)
      Button("清除", action: clear)
        .buttonStyle(.stateQuiet)
        .foregroundStyle(count == 0 ? .tertiary : .secondary)
        .disabled(count == 0)
        .padding(.trailing, 4)
      Button(action: send) {
        Text(verbatim: sendLabel)
          .padding(.horizontal, 10)
          .frame(height: 22)
          .foregroundStyle(.white)
          .background(Color.accentColor.opacity(count == 0 || busy ? 0.4 : 1), in: .rect(cornerRadius: 6))
      }
      .buttonStyle(StateButtonStyle(shape: .rounded(8), bleed: EdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2)))
      .disabled(count == 0 || busy)
    }
    .font(.callout)
    .frame(height: 28)
  }

  private func toolButton(_ value: BrowserAnnotateTool, _ title: LocalizedStringKey, symbol: String) -> some View {
    Button {
      tool = value
    } label: {
      HStack(spacing: 4) {
        Image(systemName: symbol)
        Text(title)
      }
      .padding(.horizontal, 6)
      .frame(height: 22)
      .background(tool == value ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
      .contentShape(.rect)
    }
    .buttonStyle(StateButtonStyle(shape: .rounded(6)))
    .foregroundStyle(tool == value ? .primary : .secondary)
    .accessibilityAddTraits(tool == value ? .isSelected : [])
  }
}

/// 「发给 …」 and the console row's 「发给 …」: text into the session's input line, never sent (session-io.ts
/// `insertIntoTerminal`).
@MainActor
enum BrowserSend {
  /// The button's words: 「发给 Claude」 / 「发给 Codex」 … for an agent session, 「发到终端」 for a terminal.
  static func label(_ kind: AgentKind?) -> String {
    switch kind {
    case .agent(let agent): String(ui: "发给 \(agent.shortName)")
    case .shell, nil: String(ui: "发到终端")
    }
  }

  /// The console row's errors, quoted, into the session's input line.
  static func consoleErrors(worktree: String, session: String, pages: BrowserPages, gitButtons: GitButtons)
    async throws
  {
    let state = pages.state(worktree)
    let text = BrowserAgent.formatErrorsForAgent(state.console, pageUrl: state.url, lang: AppLang.lang)
    try await AgentInput.insert(text, session: session, gitButtons: gitButtons)
  }

  /// The numbered screenshot written, then the annotations' text into the session's input line; the path.
  @discardableResult
  static func annotations(
    _ items: [BrowserAnnotate.Annotation], shot: PageShot, url: String, session: String, gitButtons: GitButtons
  ) async throws -> String {
    guard let png = burn(shot, items) else { throw GitStepError(String(ui: "截图没能保存")) }
    let path = try save(png, session: session)
    // The frames are drawn in the view's points; the agent reads the page's CSS px.
    let css = items.map { item in
      var item = item
      let z = shot.zoom > 0 ? shot.zoom : 1
      func css(_ box: BrowserAnnotate.Box) -> BrowserAnnotate.Box {
        BrowserAnnotate.Box(
          x: (box.x / z).rounded(), y: (box.y / z).rounded(), width: (box.width / z).rounded(),
          height: (box.height / z).rounded())
      }
      item.box = css(item.box)
      item.others = item.others.map { other in
        var other = other
        other.box = css(other.box)
        return other
      }
      return item
    }
    let text = BrowserAnnotate.formatAnnotations(url: url, path: path, items: css, lang: AppLang.lang)
    try await AgentInput.insert(text, session: session, gitButtons: gitButtons)
    return path
  }

  /// The largest annotated screenshot written (`MAX_ANNOTATED_PNG_BYTES`).
  static let maxPngBytes = 20 * 1024 * 1024

  /// One frame of an annotation with its number, burned in.
  private static func burnOne(_ context: CGContext, box: BrowserAnnotate.Box, region: Bool, number: Int, scale: CGFloat)
  {
    let black = CGColor(srgbRed: 10 / 255, green: 10 / 255, blue: 10 / 255, alpha: 1)
    let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    let rect = CGRect(x: box.x * scale, y: box.y * scale, width: box.width * scale, height: box.height * scale)

    let path = CGPath(roundedRect: rect, cornerWidth: 4 * scale, cornerHeight: 4 * scale, transform: nil)
    context.addPath(path)
    context.setFillColor(CGColor(srgbRed: 10 / 255, green: 10 / 255, blue: 10 / 255, alpha: 0.06))
    context.fillPath()
    context.setLineDash(phase: 0, lengths: [])
    context.setLineWidth(3 * scale)
    context.setStrokeColor(white)
    context.addPath(path)
    context.strokePath()
    context.setLineWidth(1.5 * scale)
    context.setStrokeColor(black)
    if region { context.setLineDash(phase: 0, lengths: [5 * scale, 3 * scale]) }
    context.addPath(path)
    context.strokePath()
    context.setLineDash(phase: 0, lengths: [])
    let dot = BrowserAnnotate.dotPosition(box)
    let center = CGPoint(x: (dot.left + 10) * scale, y: (dot.top + 10) * scale)
    let circle = CGRect(x: center.x - 10 * scale, y: center.y - 10 * scale, width: 20 * scale, height: 20 * scale)
    context.setFillColor(black)
    context.fillEllipse(in: circle)
    context.setLineWidth(1.5 * scale)
    context.setStrokeColor(white)
    context.strokeEllipse(in: circle)
    let label = NSAttributedString(
      string: "\(number)",
      attributes: [.font: NSFont.systemFont(ofSize: 11 * scale, weight: .semibold), .foregroundColor: NSColor.white])
    let line = CTLineCreateWithAttributedString(label)
    let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
    context.saveGState()
    context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    context.textPosition = CGPoint(
      x: center.x - bounds.width / 2 - bounds.minX, y: center.y + bounds.height / 2 + bounds.minY)
    CTLineDraw(line, context)
    context.restoreGState()
  }

  /// The screenshot with the frames and numbers burned in, at the screenshot's own scale (burn.ts).
  static func burn(_ shot: PageShot, _ items: [BrowserAnnotate.Annotation]) -> Data? {
    guard let cg = shot.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    let scale = shot.size.width > 0 ? CGFloat(cg.width) / shot.size.width : 1
    guard
      let context = CGContext(
        data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    let height = CGFloat(cg.height)
    context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
    // Top-left origin, like the page.
    context.translateBy(x: 0, y: height)
    context.scaleBy(x: 1, y: -1)
    for (index, item) in items.enumerated() {
      for box in item.boxes {
        burnOne(context, box: box, region: item.kind == .region, number: index + 1, scale: scale)
      }
    }
    guard let burned = context.makeImage() else { return nil }
    let data = NSBitmapImageRep(cgImage: burned).representation(using: .png, properties: [:])
    guard let data, data.count <= maxPngBytes else { return nil }
    return data
  }

  /// Writes the PNG to the session's folder (0700) as `<time>-annotated.png`, never over an existing file, keeping the
  /// newest `keepShots` annotated screenshots (other files are not touched); the path (`saveAnnotated`).
  static func save(_ png: Data, session: String, now: Date = Date()) throws -> String {
    let dir = try BrowserAgentRunner.sessionShots(session)
    let stamp = BrowserAgentRunner.stamp(now)
    for attempt in 0...5 {
      let path = (dir as NSString).appendingPathComponent("\(stamp)\(attempt > 0 ? "-\(attempt)" : "")-annotated.png")
      let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
      if fd < 0 {
        if errno == EEXIST { continue }
        break
      }
      // `write` may take part of the buffer at a time.
      var offset = 0
      png.withUnsafeBytes { bytes in
        while offset < bytes.count {
          let written = write(fd, bytes.baseAddress! + offset, bytes.count - offset)
          if written < 0 && errno == EINTR { continue }
          if written <= 0 { break }
          offset += written
        }
      }
      close(fd)
      guard offset == png.count else {
        unlink(path)
        break
      }
      prune(dir)
      return path
    }
    throw GitStepError(String(ui: "截图没能保存"))
  }

  private static func prune(_ dir: String) {
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
      .filter { $0.hasSuffix("-annotated.png") }.sorted()
    for name in names.dropLast(BrowserAnnotate.keepShots) {
      try? FileManager.default.removeItem(atPath: (dir as NSString).appendingPathComponent(name))
    }
  }
}
