// A Markdown file rendered in the read-only preview (PRD F17; src/renderer/panels/files/MarkdownView.tsx and
// MarkdownView.module.css). Foundation's Markdown parser (CommonMark with GitHub's tables and strikethrough) gives each
// run its block; `MarkdownBlocks.parse` groups the runs into headings, paragraphs, list items, quotes, code blocks, rules
// and tables, and each block's inline runs (bold, italic, code, links) draw as one Text. Links follow WaviKit's
// MarkdownModel: http(s) opens in the browser, #anchor scrolls to that heading, a path in the worktree opens its
// preview. Images show their alt text, raw HTML shows as text.
import AppKit
import SwiftUI
import WaviCore
import WaviKit

/// One block of the rendered file.
struct MarkdownBlock: Hashable, Identifiable, Sendable {
  enum Kind: Hashable, Sendable {
    case heading(level: Int, slug: String)
    case paragraph
    case code(language: String?, text: String)
    case rule
    /// Rows of cells, the first `headerRows` of them the header.
    case table(rows: [[AttributedString]], headerRows: Int)
  }

  var id: Int
  var kind: Kind
  /// The inline runs (empty for code, rules and tables).
  var text: AttributedString
  /// Block quotes around it.
  var quote: Int
  /// Lists around it.
  var listDepth: Int
  /// "•" or "3." on the first block of a list item.
  var marker: String?
}

enum MarkdownBlocks {
  /// The file's blocks; a file Foundation cannot parse is one paragraph of its text.
  static func parse(_ text: String) -> [MarkdownBlock] {
    let options = AttributedString.MarkdownParsingOptions(
      allowsExtendedAttributes: true, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
    guard let parsed = try? AttributedString(markdown: text, options: options) else {
      return [MarkdownBlock(id: 0, kind: .paragraph, text: AttributedString(text), quote: 0, listDepth: 0)]
    }
    var blocks: [MarkdownBlock] = []
    var startedItems = Set<Int>()
    // The table being filled: its identity, its rows by row identity in order.
    var table: (id: Int, rows: [Int: [AttributedString]], order: [Int], header: Set<Int>, quote: Int, depth: Int)?
    func flushTable() {
      guard let current = table else { return }
      let rows = current.order.map { current.rows[$0] ?? [] }
      blocks.append(
        MarkdownBlock(
          id: blocks.count, kind: .table(rows: rows, headerRows: current.order.filter(current.header.contains).count),
          text: AttributedString(), quote: current.quote, listDepth: current.depth))
      table = nil
    }

    for (intent, range) in parsed.runs[\.presentationIntent] {
      let components = intent?.components ?? []
      let quote = components.filter { $0.kind == .blockQuote }.count
      let depth = components.filter { $0.kind.listKind != nil }.count
      let inline = styled(AttributedString(parsed[range]))

      if case .tableCell(let column)? = components.first?.kind,
        let tableComponent = components.first(where: { if case .table = $0.kind { true } else { false } }),
        let row = components.first(where: { $0.kind == .tableHeaderRow || $0.kind.isTableRow })
      {
        if table?.id != tableComponent.identity {
          flushTable()
          table = (tableComponent.identity, [:], [], [], quote, depth)
        }
        if table?.rows[row.identity] == nil {
          table?.order.append(row.identity)
          if row.kind == .tableHeaderRow { table?.header.insert(row.identity) }
        }
        var cells = table?.rows[row.identity] ?? []
        while cells.count < column { cells.append(AttributedString()) }
        cells.append(inline)
        table?.rows[row.identity] = cells
        continue
      }
      flushTable()

      var marker: String?
      if let index = components.firstIndex(where: { $0.kind.isListItem }),
        case .listItem(let ordinal) = components[index].kind, !startedItems.contains(components[index].identity)
      {
        startedItems.insert(components[index].identity)
        let ordered = components[(index + 1)...].first { $0.kind.listKind != nil }?.kind == .orderedList
        marker = ordered ? "\(ordinal)." : "•"
      }

      let kind: MarkdownBlock.Kind
      switch components.first?.kind {
      case .header(let level)?:
        kind = .heading(level: level, slug: MarkdownModel.headingSlug(String(parsed[range].characters)))
      case .codeBlock(let language)?:
        var code = String(parsed[range].characters)
        if code.hasSuffix("\n") { code.removeLast() }
        kind = .code(language: language, text: code)
      case .thematicBreak?:
        kind = .rule
      default:
        kind = .paragraph
      }
      blocks.append(
        MarkdownBlock(id: blocks.count, kind: kind, text: inline, quote: quote, listDepth: depth, marker: marker))
    }
    flushTable()
    return blocks
  }

  /// Links underlined (MarkdownView.module.css `a`), images as their alt text in tertiary text.
  private static func styled(_ text: AttributedString) -> AttributedString {
    var out = text
    for run in out.runs {
      if run.link != nil { out[run.range].underlineStyle = .single }
      if run.imageURL != nil { out[run.range].foregroundColor = Color(nsColor: .tertiaryLabelColor) }
    }
    return out
  }
}

extension PresentationIntent.Kind {
  fileprivate var isListItem: Bool {
    if case .listItem = self { true } else { false }
  }

  fileprivate var isTableRow: Bool {
    if case .tableRow = self { true } else { false }
  }

  /// The list a component opens, if it is one.
  fileprivate var listKind: PresentationIntent.Kind? {
    self == .orderedList || self == .unorderedList ? self : nil
  }
}

struct MarkdownView: View {
  let store: FilesStore
  let root: String
  let path: String
  let blocks: [MarkdownBlock]

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          ForEach(blocks) { block in
            row(block).id(block.anchor ?? "block-\(block.id)")
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
      }
      .tint(.primary)
      .environment(
        \.openURL,
        OpenURLAction { url in
          follow(url, proxy)
          return .handled
        })
    }
    .accessibilityLabel(Text("\(path) 预览"))
  }

  @ViewBuilder
  private func row(_ block: MarkdownBlock) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      if block.listDepth > 0 {
        Text(verbatim: block.marker ?? "")
          .foregroundStyle(.secondary)
          .frame(width: 20, alignment: .leading)
          .padding(.leading, CGFloat(block.listDepth - 1) * 20)
      }
      content(block)
    }
    .padding(.leading, block.quote > 0 ? 12 : 0)
    .overlay(alignment: .leading) {
      if block.quote > 0 { Rectangle().fill(.separator).frame(width: 2) }
    }
    .foregroundStyle(block.quote > 0 ? .secondary : .primary)
    .padding(.top, block.isHeading ? 12 : 0)
  }

  @ViewBuilder
  private func content(_ block: MarkdownBlock) -> some View {
    switch block.kind {
    case .heading(let level, _):
      VStack(alignment: .leading, spacing: 6) {
        Text(block.text)
          .font(Self.headingFont(level))
          .foregroundStyle(level >= 5 ? .secondary : .primary)
        if level <= 2 { Divider() }
      }
    case .paragraph:
      Text(block.text)
    case .code(_, let text):
      ScrollView(.horizontal) {
        Text(verbatim: text)
          .font(.system(size: 12, design: .monospaced))
          .fixedSize(horizontal: true, vertical: false)
          .padding(.vertical, 8)
          .padding(.horizontal, 12)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: 8).fill(.quinary))
    case .rule:
      Divider()
    case .table(let rows, let headerRows):
      ScrollView(.horizontal) {
        Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 4) {
          ForEach(rows.indices, id: \.self) { index in
            GridRow {
              ForEach(rows[index].indices, id: \.self) { column in
                Text(rows[index][column]).fontWeight(index < headerRows ? .semibold : nil)
              }
            }
            Divider().gridCellUnsizedAxes(.horizontal)
          }
        }
      }
    }
  }

  /// MarkdownView.module.css: h1 title-l, h2 title-m, h3–h4 body heading, h5–h6 caption strong in secondary.
  private static func headingFont(_ level: Int) -> Font {
    switch level {
    case 1: .title2.weight(.semibold)
    case 2: .title3.weight(.semibold)
    case 3, 4: .headline
    default: .caption.weight(.semibold)
    }
  }

  /// MarkdownView.tsx `follow`: http(s) → the browser, #anchor → that heading, a path in the worktree → its preview.
  private func follow(_ url: URL, _ proxy: ScrollViewProxy) {
    switch MarkdownModel.resolveHref(url.absoluteString, from: path) {
    case .url(let address)?:
      if let target = URL(string: address) { NSWorkspace.shared.open(target) }
    case .anchor(let id)?:
      withAnimation { proxy.scrollTo(id, anchor: .top) }
    case .file(let target, _)?:
      Task { if let found = await store.existing(root, target) { store.showPreview(root, found) } }
    case nil:
      break
    }
  }
}

extension MarkdownBlock {
  var isHeading: Bool {
    if case .heading = kind { true } else { false }
  }

  /// The heading's anchor (MarkdownModel.headingSlug), the id `#anchor` links scroll to.
  var anchor: String? {
    if case .heading(_, let slug) = kind { slug } else { nil }
  }
}
