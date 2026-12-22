// The page of a terminal session with no conversation to read (PRD F22, Figma C‴ `2776:4352`, T1–T4): its terminal at this
// phone's width. The phone tells the Mac how many columns and rows it has, the program lays itself out for them, and the
// rows come back as text in cells; the composer floats under them, with a row of the keys a phone's keyboard lacks.
// A full-screen program scrolls its own view: a drag there is its wheel.
import SwiftUI
import UIKit

struct TerminalFeed: View {
  let session: RemoteSession
  @Environment(AppModel.self) private var model
  @ScaledMetric(relativeTo: .footnote) private var points: CGFloat = 12
  @State private var keys = false
  /// The page's room at rest: the keyboard and the key row lie over the terminal, they do not resize it.
  @State private var room = CGSize.zero
  @State private var typing = false
  @State private var asked = false
  /// The rows of the drag under way that were sent.
  @State private var turned = 0
  @State private var turning = false

  private var font: TerminalFont { TerminalFont(points: min(max(points, 9), 24)) }
  private var screen: TerminalScreen? { model.terminal }
  private var waiting: Bool { session.status == .needsYou }

  private struct Asked: Equatable {
    let cols: Int
    let rows: Int
  }
  private var size: Asked? {
    terminalSize(width: room.width - 2 * Metric.margin, height: room.height, cell: font.cell).map { Asked(cols: $0.cols, rows: $0.rows) }
  }

  var body: some View {
    let font = font
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        if let screen {
          ForEach(screen.rows) { row in
            TerminalRowView(runs: row.runs, cursor: screen.cursor?.at == row.id ? screen.cursor?.col : nil, font: font)
          }
        } else if model.isOpen, session.status != .exited {
          StartingRow(agent: session.agent).padding(.vertical, 8)
        }
      }
      .padding(.horizontal, Metric.margin)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .onTapGesture { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
    }
    .defaultScrollAnchor(.top, for: .alignment)
    .defaultScrollAnchor(.bottom, for: .initialOffset)
    .defaultScrollAnchor(.bottom, for: .sizeChanges)
    .scrollEdgeEffectStyle(.hard, for: .top)
    .scrollDismissesKeyboard(.interactively)
    .scrollDisabled(screen?.full == true)
    .simultaneousGesture(wheel, isEnabled: screen?.full == true)
    .onGeometryChange(for: CGSize.self) { proxy in
      CGSize(width: proxy.size.width, height: proxy.size.height - proxy.safeAreaInsets.top - proxy.safeAreaInsets.bottom)
    } action: { settle($0) }
    .safeAreaBar(edge: .top) { LinkNotice() }
    .safeAreaBar(edge: .bottom) {
      VStack(spacing: 8) {
        PromptBar(prompts: model.prompts.filter { $0.sessionId == session.id }.sorted { $0.createdAt < $1.createdAt })
        Composer(remote: session, keys: $keys)
      }
    }
    // The agent asks in its own screen: the keys that answer are there (T3).
    .onChange(of: waiting, initial: true) { _, waits in if waits { keys = true } }
    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in typing = true }
    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in typing = false }
    .task(id: size) {
      guard let size else { return }
      // Once it settles: every size on the way would have the program draw itself again.
      if asked { try? await Task.sleep(for: .milliseconds(350)) }
      guard !Task.isCancelled else { return }
      asked = true
      await model.showTerminal(session.id, cols: size.cols, rows: size.rows)
    }
  }

  /// Less height while the keyboard or the key row is up is not another room; anything else is.
  private func settle(_ next: CGSize) {
    guard next.width != room.width || next.height > room.height || !(typing || keys) else { return }
    room = next
  }

  /// One wheel row per row dragged; what is dragged while a request is on its way goes with the next.
  private var wheel: some Gesture {
    DragGesture(minimumDistance: 8)
      .onChanged { turn(to: Int($0.translation.height / font.cell.height)) }
      .onEnded { _ in turned = 0 }
  }

  private func turn(to dragged: Int) {
    let rows = min(max(turned - dragged, -100), 100)
    guard rows != 0, !turning else { return }
    turned -= rows
    turning = true
    Task {
      _ = await model.call(.terminalScroll(session: session.id, rows: rows))
      turning = false
    }
  }
}

/// JetBrains Mono at a size, and its cell.
struct TerminalFont: Equatable {
  let points: CGFloat
  let cell: CGSize

  init(points: CGFloat) {
    self.points = points
    let font = UIFont(name: "JetBrainsMono-Regular", size: points) ?? .monospacedSystemFont(ofSize: points, weight: .regular)
    cell = CGSize(width: ("0" as NSString).size(withAttributes: [.font: font]).width, height: ceil(font.lineHeight))
  }

  func font(bold: Bool, italic: Bool) -> Font {
    let base = Font.custom(bold ? "JetBrainsMono-Medium" : "JetBrainsMono-Regular", fixedSize: points)
    return italic ? base.italic() : base
  }
}

/// One row, drawn on its grid of cells: a character from another font (Chinese) keeps its two cells.
private struct TerminalRowView: View, Equatable {
  let runs: [TerminalRun]
  let cursor: Int?
  let font: TerminalFont

  var body: some View {
    Canvas { context, size in
      let cell = font.cell
      let pieces = terminalPieces(runs)
      func frame(_ piece: TerminalPiece) -> CGRect {
        CGRect(x: CGFloat(piece.col) * cell.width, y: 0, width: CGFloat(piece.cells) * cell.width, height: size.height)
      }
      for piece in pieces {
        if let fill = colors(runs[piece.run]).1 { context.fill(Path(frame(piece)), with: .color(fill)) }
      }
      if let cursor {
        context.fill(Path(CGRect(x: CGFloat(cursor) * cell.width, y: 0, width: cell.width, height: size.height)),
          with: .color(.accentColor.opacity(0.4)))
      }
      for piece in pieces where !piece.text.allSatisfy({ $0 == " " }) || runs[piece.run].has(8) {
        let run = runs[piece.run]
        var text = Text(verbatim: piece.text).font(font.font(bold: run.has(1), italic: run.has(4))).foregroundStyle(colors(run).0)
        if run.has(8) { text = text.underline() }
        if run.has(32) { text = text.strikethrough() }
        let resolved = context.resolve(text)
        let box = frame(piece)
        // A wide character sits in the middle of its two cells; the rest starts at its cell.
        let x = run.has(64) ? box.midX - resolved.measure(in: CGSize(width: 100, height: 100)).width / 2 : box.minX
        context.draw(resolved, at: CGPoint(x: x, y: size.height / 2), anchor: .leading)
      }
    }
    .frame(maxWidth: .infinity)
    .frame(height: font.cell.height)
    .accessibilityElement()
    .accessibilityLabel(Text(verbatim: runs.map(\.t).joined()))
    .accessibilityHidden(runs.isEmpty)
  }

  /// The text's colour and the fill behind it (nil: none).
  private func colors(_ run: TerminalRun) -> (Color, Color?) {
    var text = run.f.map(Color.terminal) ?? .textPrimary
    if run.has(2) { text = text.opacity(0.6) }
    let fill = run.b.map(Color.terminal)
    return run.has(16) ? (fill ?? .bgApp, text) : (text, fill)
  }
}

extension Color {
  /// A terminal's colour: the first sixteen are the system's, as the Mac's terminal paints them.
  fileprivate static func terminal(_ color: TerminalRun.Color) -> Color {
    switch color {
    case .hex(let hex): return Color(uiColor: UIColor(hex: hex))
    case .ansi(let code):
      let named: [UIColor] = [.label, .systemRed, .systemGreen, .systemOrange, .systemBlue, .systemPurple, .systemCyan,
        .secondaryLabel, .secondaryLabel, .systemRed, .systemGreen, .systemYellow, .systemBlue, .systemPink, .systemTeal, .label]
      if named.indices.contains(code) { return Color(uiColor: named[code]) }
      let (r, g, b) = ansiCube(code)
      return Color(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255)
    }
  }
}

/// The keys a phone's keyboard lacks (Figma T2 / T3), each sent as it is pressed; ctrl opens its letters.
struct TerminalKeys: View {
  let session: String
  @Environment(AppModel.self) private var model
  @AppStorage("haptics.enabled") private var haptics = true
  @State private var presses = 0

  private static let letters = "cdklorztabefghijmnpqsuvwxy"

  var body: some View {
    HStack(spacing: 0) {
      key("esc", word: "esc", label: "Esc")
      key("tab", word: "tab", label: "Tab")
      key("shift-tab", word: "⇧tab", label: "Shift Tab")
      Menu {
        ForEach(Array(Self.letters), id: \.self) { letter in
          Button("ctrl \(letter.uppercased())") { press("ctrl-\(letter)") }
        }
      } label: {
        cap { Text(verbatim: "ctrl") }
      }
      .accessibilityLabel(Text(verbatim: "Control"))
      key("left", symbol: "arrow.left", label: "←")
      key("up", symbol: "arrow.up", label: "↑")
      key("down", symbol: "arrow.down", label: "↓")
      key("right", symbol: "arrow.right", label: "→")
      key("enter", symbol: "return", label: "Return")
    }
    .buttonStyle(.plain)
    .padding(.horizontal, 6)
    .glass(22, interactive: true)
    .disabled(!model.isOpen)
    .sensoryFeedback(trigger: presses) { _, _ in haptics ? .impact(weight: .light) : nil }
  }

  private func key(_ name: String, word: String, label: String) -> some View {
    Button { press(name) } label: { cap { Text(verbatim: word) } }.accessibilityLabel(Text(verbatim: label))
  }

  private func key(_ name: String, symbol: String, label: String) -> some View {
    Button { press(name) } label: { cap { Image(systemName: symbol) } }.accessibilityLabel(Text(verbatim: label))
  }

  private func cap(@ViewBuilder _ content: () -> some View) -> some View {
    content().font(.system(size: 15)).foregroundStyle(Color.textPrimary).lineLimit(1).fixedSize()
      .frame(maxWidth: .infinity).frame(height: Metric.touch).contentShape(Rectangle())
  }

  private func press(_ name: String) {
    presses += 1
    model.press(name, in: session)
  }
}
