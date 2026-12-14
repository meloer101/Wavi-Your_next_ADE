// The agent's words as Markdown blocks (src/renderer/gui/ChatMarkdown.tsx, Chat.module.css; Figma 147): headings,
// paragraphs, lists with task boxes, quotes, tables, rules, and code blocks coloured by WaviCore's CodeHighlighter in
// the terminal's colours (Inspector/Files/CodeColors.swift, Figma 90C) — plain at once, coloured once highlighted.
import AppKit
import SwiftUI
import WaviCore
import WaviKit

/// The agent's words, parsed when the item was made (`AgentText`), at the transcript's reading size in 对话's fonts
/// (code blocks keep the monospaced face).
struct AgentTextView: View {
  let text: AgentText

  var body: some View {
    MarkdownBlocksView(blocks: text.blocks)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct MarkdownBlocksView: View {
  let blocks: [RenderedBlock]

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
        BlockMarkdown(block: block)
      }
    }
  }
}

private struct BlockMarkdown: View {
  let block: RenderedBlock

  var body: some View {
    switch block {
    case .heading(let level, let text):
      Text(text)
        .chatMessageFont(points: level == 1 ? 17 : level == 2 ? 15 : 13, weight: .semibold)
        .textSelection(.enabled)
        .padding(.top, level <= 2 ? 4 : 0)
    case .paragraph(let text):
      BodyText(text: text)
    case .code(let language, let code, let open):
      CodeBlockView(language: language, code: code, open: open)
    case .list(let items):
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let checked = item.checked {
              Image(systemName: checked ? "checkmark.square" : "square")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            } else {
              Text(verbatim: item.marker).chatMessageFont().foregroundStyle(.secondary).monospacedDigit()
            }
            BodyText(text: item.text)
          }
          .padding(.leading, CGFloat(item.depth) * 18)
        }
      }
    case .quote(let blocks):
      MarkdownBlocksView(blocks: blocks)
        .foregroundStyle(.secondary)
        .padding(.leading, 12)
        .overlay(alignment: .leading) { Rectangle().fill(.separator).frame(width: 2) }
    case .table(let header, let alignments, let rows):
      MarkdownTable(header: header, alignments: alignments, rows: rows)
    case .rule:
      Divider()
    case .pictures(let pictures):
      MarkdownPictures(pictures: pictures)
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
      if !alts.isEmpty { BodyText(text: AttributedString(alts.joined(separator: " "))) }
    }
  }
}

private struct BodyText: View {
  let text: AttributedString

  var body: some View {
    Text(text)
      .chatMessageFont()
      .lineSpacing(ChatFont.bodySpacing)
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
  }
}

/// A table: hairlines between rows, its header in the semibold weight, each column aligned as written.
private struct MarkdownTable: View {
  let header: [AttributedString]
  let alignments: [ChatMarkdownAlignment]
  let rows: [[AttributedString]]

  var body: some View {
    ScrollView(.horizontal) {
      Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
        GridRow {
          ForEach(Array(header.enumerated()), id: \.offset) { i, cell in
            Text(cell).fontWeight(.semibold).gridColumnAlignment(alignment(i))
          }
        }
        Divider()
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
          GridRow {
            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in Text(cell) }
          }
        }
      }
      .chatMessageFont()
      .textSelection(.enabled)
      .padding(.vertical, 2)
    }
    .scrollIndicators(.never)
  }

  private func alignment(_ i: Int) -> HorizontalAlignment {
    switch i < alignments.count ? alignments[i] : .leading {
    case .leading: .leading
    case .center: .center
    case .trailing: .trailing
    }
  }
}

/// A fenced code block: a hairline box with its language and copy over the code, which scrolls sideways; coloured by
/// the highlighter for a language it knows.
struct CodeBlockView: View {
  let language: String?
  let code: String
  /// Still being written: drawn plain, coloured once it closes (highlighting each streamed piece would queue jobs).
  var open = false
  /// The coloured code, for the code it was made from.
  @State private var colored: (code: String, text: AttributedString)?
  @State private var hovering = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 6) {
        Text(verbatim: language ?? "").font(.system(size: 11)).foregroundStyle(.tertiary)
        Spacer(minLength: 0)
        CopyButton(text: code).opacity(hovering ? 1 : 0)
      }
      .padding(.horizontal, 10)
      .padding(.top, 4)
      ScrollView(.horizontal) {
        Text(colored?.code == code ? colored!.text : AttributedString(code))
          .font(ChatFont.code)
          .lineSpacing(2)
          .textSelection(.enabled)
          .fixedSize()
          .padding(.horizontal, 10)
          .padding(.bottom, 8)
      }
      .scrollIndicators(.never)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.fill.quinary, in: .rect(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    .onHover { hovering = $0 }
    .task(id: open ? nil : code) {
      guard !open, let language, !language.isEmpty else { return }
      let source = code
      guard let lines = await CodeHighlighter.shared.lines(source, language: language) else { return }
      colored = (source, Self.attributed(lines))
    }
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
