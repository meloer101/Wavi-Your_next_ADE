// The agent's words as Markdown blocks (PRD v1.351, Figma 159; src/renderer/gui/ChatMarkdown.tsx): headings, lists and
// quotes drawn with hairlines only; tables, callouts (GitHub alerts, Claude Code's Insight) and code blocks on light
// panels; `code` on a grey rounded chip; a link after its site's favicon, underlined. Every size and gap follows the
// body size (ChatType). Code blocks are coloured by WaviCore's CodeHighlighter in the terminal's colours
// (Inspector/Files/CodeColors.swift, Figma 90C) — plain at once, coloured once highlighted.
import AppKit
import SwiftUI
import WaviCore
import WaviKit

/// The agent's words, parsed when the item was made (`AgentText`), at the transcript's reading size in 对话's fonts
/// (code keeps the monospaced face).
struct AgentTextView: View {
  let text: AgentText

  var body: some View {
    MarkdownBlocksView(blocks: text.blocks)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Blocks top to bottom: S apart, S + 8 before a heading and 6 after it.
private struct MarkdownBlocksView: View {
  let blocks: [RenderedBlock]
  @Environment(\.chatSize) private var chatSize

  var body: some View {
    let s = ChatSize.points(chatSize)
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { i, block in
        BlockMarkdown(block: block)
          .padding(.top, i == 0 ? 0 : Self.gap(after: blocks[i - 1], before: block, s))
      }
    }
  }

  private static func gap(after previous: RenderedBlock, before block: RenderedBlock, _ s: CGFloat) -> CGFloat {
    if case .heading = block { return ChatType.beforeHeading(s) }
    if case .heading = previous { return ChatType.afterHeading }
    return ChatType.block(s)
  }
}

private struct BlockMarkdown: View {
  let block: RenderedBlock
  @Environment(\.chatSize) private var chatSize

  var body: some View {
    let s = ChatSize.points(chatSize)
    switch block {
    case .heading(let level, let text):
      InlineText(text: text, size: ChatType.heading(level, s), line: ChatType.headingLine(level, s), weight: .semibold)
    case .paragraph(let text):
      InlineText(text: text)
    case .code(let language, let code, let open):
      CodeBlockView(language: language, code: code, open: open)
    case .list(let items):
      MarkdownList(items: items)
    case .quote(let blocks):
      // Figma 159: a 2 pt bar at 25 % and the words in the secondary colour.
      HStack(alignment: .top, spacing: 12) {
        Rectangle().fill(.primary.opacity(0.25)).frame(width: 2)
        MarkdownBlocksView(blocks: blocks).foregroundStyle(.secondary)
      }
      .fixedSize(horizontal: false, vertical: true)
    case .callout(let kind, let blocks):
      CalloutView(kind: kind, blocks: blocks)
    case .table(let header, let alignments, let rows):
      MarkdownTable(header: header, alignments: alignments, rows: rows)
    case .rule:
      Divider()
    case .pictures(let pictures):
      MarkdownPictures(pictures: pictures)
    }
  }
}

// MARK: - Inline

/// A run of inline Markdown at a size of the scale (the body by default): `code` on a grey rounded chip, a link after
/// its site's favicon (the globe while there is none), underlined in the text's own colour.
struct InlineText: View {
  let text: AttributedString
  var size: CGFloat?
  var line: CGFloat?
  var weight: NSFont.Weight?
  @Environment(\.chatSize) private var chatSize

  var body: some View {
    let s = ChatSize.points(chatSize)
    let points = size ?? s
    let spacing = ChatType.spacing(points, line: line ?? ChatType.bodyLine(s))
    let drawn = Self.text(text, size: points, favicons: Favicons.shared)
    drawn
      .modifier(MessageFontModifier(points: size, weight: weight))
      .lineSpacing(spacing)
      .tint(.primary)
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      .background(alignment: .topLeading) {
        // Selectable text is not drawn through a TextRenderer: the chips are drawn by the same text laid out the same
        // way under it, which draws nothing else.
        if Self.hasCode(text) {
          drawn
            .modifier(MessageFontModifier(points: size, weight: weight))
            .lineSpacing(spacing)
            .textRenderer(InlineCodeRenderer())
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
        }
      }
  }

  private static func hasCode(_ text: AttributedString) -> Bool {
    text.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true }
  }

  /// The runs as one Text: code runs marked for their chip (a thin space each side makes room for it), links after
  /// their icon.
  static func text(_ attributed: AttributedString, size: CGFloat, favicons: Favicons) -> Text {
    var out = Text(verbatim: "")
    for run in attributed.runs {
      var piece = AttributedString(attributed[run.range])
      if run.inlinePresentationIntent?.contains(.code) == true {
        piece.font = .system(size: ChatType.mono(size), design: .monospaced)
        out = out + Text(verbatim: "\u{2009}") + Text(piece).customAttribute(InlineCodeChip())
          + Text(verbatim: "\u{2009}")
      } else if let url = run.link {
        piece.underlineStyle = .single
        out = out + linkIcon(url, size: size, favicons: favicons) + Text(verbatim: "\u{2009}") + Text(piece)
      } else {
        out = out + Text(piece)
      }
    }
    return out
  }

  private static func linkIcon(_ url: URL, size: CGFloat, favicons: Favicons) -> Text {
    guard let icon = favicons.icon(for: url) else {
      return Text(Image(systemName: "globe")).font(.system(size: size - 2))
    }
    let side = size
    let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
      let path = NSBezierPath(roundedRect: rect, xRadius: side * 0.2, yRadius: side * 0.2)
      path.addClip()
      icon.draw(in: rect)
      return true
    }
    return Text(Image(nsImage: image)).baselineOffset(-side * 0.18)
  }
}

/// Marks a `code` run for InlineCodeRenderer.
private struct InlineCodeChip: TextAttribute {}

/// Draws only a grey rounded chip where each `code` run is (Figma 159: 8 % of the text colour, radius 4); the text is
/// the selectable copy's on top.
private struct InlineCodeRenderer: TextRenderer {
  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    for line in layout {
      for run in line where run[InlineCodeChip.self] != nil {
        let rect = run.typographicBounds.rect.insetBy(dx: -3, dy: -1)
        context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(.primary.opacity(0.08)))
      }
    }
  }
}

/// `chatMessageFont()` at the body size, or at `points` and `weight` for a heading.
private struct MessageFontModifier: ViewModifier {
  let points: CGFloat?
  let weight: NSFont.Weight?

  func body(content: Content) -> some View {
    if let points {
      content.chatMessageFont(points: points, weight: weight ?? .regular)
    } else {
      content.chatMessageFont()
    }
  }
}

// MARK: - Lists

/// Figma 159: a 20 pt marker column (28 for numbers, right-aligned), the wrapped lines aligned with the text; items
/// 4 apart; a nested item indented one marker column.
private struct MarkdownList: View {
  let items: [RenderedBlock.Item]
  @Environment(\.chatSize) private var chatSize

  var body: some View {
    let s = ChatSize.points(chatSize)
    let ordered = items.contains { $0.marker.hasSuffix(".") }
    let column: CGFloat = ordered ? 28 : 20
    VStack(alignment: .leading, spacing: 4) {
      ForEach(Array(items.enumerated()), id: \.offset) { _, item in
        HStack(alignment: .firstTextBaseline, spacing: 0) {
          // A number right-aligned in 20 with 8 after it; a bullet in 20.
          if item.marker.hasSuffix(".") {
            marker(item, s).frame(width: column - 8, alignment: .trailing).padding(.trailing, 8)
          } else {
            marker(item, s).frame(width: ordered ? column : 20, alignment: .leading)
          }
          InlineText(text: item.text)
        }
        .padding(.leading, CGFloat(item.depth) * column)
      }
    }
  }

  @ViewBuilder private func marker(_ item: RenderedBlock.Item, _ s: CGFloat) -> some View {
    if let checked = item.checked {
      Image(systemName: checked ? "checkmark.square" : "square").font(.system(size: s - 2))
    } else if item.marker.hasSuffix(".") {
      Text(verbatim: item.marker).chatMessageFont().monospacedDigit()
    } else {
      Text(verbatim: item.marker).chatMessageFont().padding(.leading, 4)
    }
  }
}

// MARK: - Panels

/// Figma 159: a GitHub alert on 12 % of its colour, its icon and name above the words; an Insight on the 5 % panel
/// under a star on a yellow tile.
private struct CalloutView: View {
  let kind: ChatCallout
  let blocks: [RenderedBlock]
  @Environment(\.chatSize) private var chatSize

  var body: some View {
    let s = ChatSize.points(chatSize)
    VStack(alignment: .leading, spacing: kind == .insight ? 6 : 4) {
      HStack(spacing: kind == .insight ? 8 : 6) {
        if kind == .insight {
          Image(systemName: "star.fill")
            .font(.system(size: s - 4))
            .foregroundStyle(.yellow)
            .frame(width: 20, height: 20)
            .background(.yellow.opacity(0.16), in: .rect(cornerRadius: 6))
        } else {
          Image(systemName: Self.symbol(kind)).font(.system(size: s - 2, weight: .medium))
        }
        Text(Self.title(kind)).font(.system(size: ChatType.small(s), weight: .semibold))
      }
      .foregroundStyle(kind == .insight ? AnyShapeStyle(.primary) : AnyShapeStyle(Self.color(kind)))
      .frame(minHeight: ChatType.smallLine(s))
      MarkdownBlocksView(blocks: blocks)
    }
    .padding(ChatType.panelPadding)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      kind == .insight ? AnyShapeStyle(.primary.opacity(0.05)) : AnyShapeStyle(Self.color(kind).opacity(0.12)),
      in: .rect(cornerRadius: ChatType.panelRadius))
  }

  static func title(_ kind: ChatCallout) -> LocalizedStringResource {
    switch kind {
    case .note: "备注"
    case .tip: "提示"
    case .important: "重要"
    case .warning: "注意"
    case .caution: "警告"
    case .insight: "Insight"
    }
  }

  static func symbol(_ kind: ChatCallout) -> String {
    switch kind {
    case .note: "info.circle"
    case .tip: "lightbulb"
    case .important: "exclamationmark.bubble"
    case .warning: "exclamationmark.triangle"
    case .caution, .insight: "exclamationmark.octagon"
    }
  }

  static func color(_ kind: ChatCallout) -> Color {
    switch kind {
    case .note: .blue
    case .tip: .green
    case .important: .purple
    case .warning: .orange
    case .caution, .insight: .red
    }
  }
}

/// Figma 159: a table in a 10 pt rounded hairline box, its header on the 5 % panel, rows a hairline apart, cells
/// 8 / 12 in, in the small size; each column aligned as written.
private struct MarkdownTable: View {
  let header: [AttributedString]
  let alignments: [ChatMarkdownAlignment]
  let rows: [[AttributedString]]
  @Environment(\.chatSize) private var chatSize

  var body: some View {
    let s = ChatSize.points(chatSize)
    Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
      GridRow {
        ForEach(Array(header.enumerated()), id: \.offset) { i, cell in
          cellView(cell, i, s, header: true)
        }
      }
      .background(.primary.opacity(0.05))
      Divider()
      ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
        GridRow {
          ForEach(Array(row.enumerated()), id: \.offset) { i, cell in cellView(cell, i, s, header: false) }
        }
        if r < rows.count - 1 { Divider().opacity(0.7) }
      }
    }
    .clipShape(.rect(cornerRadius: ChatType.panelRadius))
    .overlay(RoundedRectangle(cornerRadius: ChatType.panelRadius).strokeBorder(.separator))
  }

  private func cellView(_ cell: AttributedString, _ i: Int, _ s: CGFloat, header: Bool) -> some View {
    InlineText(
      text: cell, size: ChatType.small(s), line: ChatType.smallLine(s), weight: header ? .semibold : nil
    )
    .padding(.vertical, 8)
    .padding(.horizontal, 12)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment(i))
    .gridColumnAlignment(horizontal(i))
  }

  private func horizontal(_ i: Int) -> HorizontalAlignment {
    switch i < alignments.count ? alignments[i] : .leading {
    case .leading: .leading
    case .center: .center
    case .trailing: .trailing
    }
  }

  private func alignment(_ i: Int) -> Alignment {
    switch i < alignments.count ? alignments[i] : .leading {
    case .leading: .topLeading
    case .center: .top
    case .trailing: .topTrailing
    }
  }
}

/// A paragraph's pictures (ChatMarkdown.tsx `img`): those that name a file the chat draws, read against the session's
/// folder, as thumbnails that open the preview; the others as their alt text.
private struct MarkdownPictures: View {
  let pictures: [RenderedBlock.MarkdownPicture]
  @Environment(\.chatFolder) private var cwd

  var body: some View {
    let paths = pictures.map { GuiFeed.markdownImagePath($0.src, cwd: cwd) }
    var seen: Set<String> = []
    let shown = paths.compactMap { $0 }.filter { seen.insert($0).inserted }
    let alts = zip(pictures, paths).compactMap { picture, path in
      path == nil && !picture.alt.isEmpty ? picture.alt : nil
    }
    VStack(alignment: .leading, spacing: 6) {
      if !shown.isEmpty { ImageRow(paths: shown) }
      if !alts.isEmpty { InlineText(text: AttributedString(alts.joined(separator: " "))) }
    }
  }
}

/// A fenced code block (Figma 159): the 5 % panel, its language and copy on a 30 pt top line over the code, which
/// scrolls sideways; coloured by the highlighter for a language it knows.
struct CodeBlockView: View {
  let language: String?
  let code: String
  /// Still being written: drawn plain, coloured once it closes (highlighting each streamed piece would queue jobs).
  var open = false
  /// The coloured code, for the code it was made from.
  @State private var colored: (code: String, text: AttributedString)?
  @State private var hovering = false
  @Environment(\.chatSize) private var chatSize

  var body: some View {
    let s = ChatSize.points(chatSize)
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 6) {
        Text(verbatim: Self.name(language)).font(.system(size: ChatType.caption(s))).foregroundStyle(.secondary)
        Spacer(minLength: 0)
        CopyButton(text: code).opacity(hovering ? 1 : 0)
      }
      .padding(.horizontal, 14)
      .padding(.top, 4)
      .frame(height: 30)
      ScrollView(.horizontal) {
        Text(colored?.code == code ? colored!.text : AttributedString(code))
          .font(.system(size: ChatType.mono(s), design: .monospaced))
          .lineSpacing(ChatType.spacing(ChatType.mono(s), line: ChatType.smallLine(s)))
          .textSelection(.enabled)
          .fixedSize()
          .padding(.horizontal, 14)
          .padding(.top, 6)
          .padding(.bottom, 14)
      }
      .scrollIndicators(.never)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.primary.opacity(0.05), in: .rect(cornerRadius: ChatType.panelRadius))
    .onHover { hovering = $0 }
    .task(id: open ? nil : code) {
      guard !open, let language, !language.isEmpty else { return }
      let source = code
      guard let lines = await CodeHighlighter.shared.lines(source, language: language) else { return }
      colored = (source, Self.attributed(lines))
    }
  }

  /// The language as people name it (`ts` → TypeScript); one not listed as written.
  static func name(_ language: String?) -> String {
    guard let language, !language.isEmpty else { return "" }
    let names = [
      "ts": "TypeScript", "typescript": "TypeScript", "tsx": "TSX", "js": "JavaScript", "javascript": "JavaScript",
      "jsx": "JSX", "swift": "Swift", "py": "Python", "python": "Python", "rb": "Ruby", "ruby": "Ruby", "go": "Go",
      "rs": "Rust", "rust": "Rust", "sh": "Shell", "bash": "Shell", "zsh": "Shell", "shell": "Shell", "json": "JSON",
      "yaml": "YAML", "yml": "YAML", "toml": "TOML", "html": "HTML", "css": "CSS", "md": "Markdown",
      "markdown": "Markdown", "sql": "SQL", "kt": "Kotlin", "kotlin": "Kotlin", "java": "Java", "c": "C", "cpp": "C++",
      "diff": "Diff",
    ]
    return names[language] ?? language
  }

  /// The code with its colours; plain until then and for a language the highlighter does not know.
  static func attributed(_ lines: [[HighlightToken]]) -> AttributedString {
    var out = AttributedString()
    for (i, line) in lines.enumerated() {
      if i > 0 { out += AttributedString("\n") }
      out += CodeColors.attributed(line)
    }
    return out
  }
}
