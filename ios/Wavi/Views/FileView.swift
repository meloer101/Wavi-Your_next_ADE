// The file an agent's reply points at, read-only (PRD F22 v1.230, Figma 104A): the Mac reads it inside the session's
// folder and the phone draws it with its line numbers, both ways, at the line the chip named.
import SwiftUI

struct FileView: View {
  let session: String
  let path: String
  let line: Int?
  /// What WaviTests/ShellShots hands the page instead of the Mac's answer.
  var fixture: RemoteFilePreview?
  @Environment(AppModel.self) private var model
  @State private var preview: RemoteFilePreview?
  @State private var error: String?

  var body: some View {
    Group {
      if let preview {
        switch preview.kind {
        case "text": FileText(text: preview.text ?? "", line: line)
        case "binary": EmptyState(title: String(localized: "这个文件是二进制文件，不能在这里显示"))
        case "too-large": EmptyState(title: String(localized: "这个文件太大，不能在这里显示"))
        default: EmptyState(title: String(localized: "这个文件不在会话目录里"))
        }
      } else if let error {
        EmptyState(title: error)
      } else {
        Spinner(color: .textSecondary).frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel("正在读取文件")
      }
    }
    .background(Color.bgApp)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      // Figma C7: the name over its folder, and the system share sheet for the text.
      ToolbarItem(placement: .principal) {
        NavTitle(title: fileRefName(path), subtitle: String(splitPath(path).dir.dropLast()))
      }
      if preview?.kind == "text", let text = preview?.text {
        ToolbarItem(placement: .topBarTrailing) {
          ShareLink(item: text, preview: SharePreview(fileRefName(path))) { Label("分享", systemImage: "square.and.arrow.up") }
        }
      }
    }
    .task {
      if let fixture {
        preview = fixture
        return
      }
      let result = await model.call(.file(session: session, path: path))
      if let data = result.decode(RemoteFilePreview.self) { preview = data } else { error = failureText(result.error, String(localized: "没有读到文件")) }
    }
  }
}

/// How many terminal cells a line takes: East Asian wide and fullwidth characters (CJK, kana, Hangul, fullwidth forms) are
/// two, everything else one. In a monospaced font a line is as wide as this says, so the widest line is the one with the
/// most cells, not the one with the most characters.
func displayWidth(_ line: some StringProtocol) -> Int {
  line.unicodeScalars.reduce(0) { total, scalar in
    switch scalar.value {
    case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x20000...0x3FFFD:
      return total + 2
    default:
      return total + 1
    }
  }
}

/// The longest a drawn line gets: a minified bundle is one line of a megabyte, which is no use to read here and too much to
/// lay out as one `Text`.
let maxFileLineLength = 2000

/// `text` as the lines the page draws: each cut at `maxFileLineLength` characters, a cut line ending in "…".
func fileLines(_ text: String) -> [String] {
  text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
    line.count > maxFileLineLength ? String(line.prefix(maxFileLineLength)) + "…" : String(line)
  }
}

/// The file as numbered lines, never wrapped: the view scrolls both ways, from the top left (as the diff view does), and
/// opens at `line` when the chip named one.
private struct FileText: View {
  let lines: [String]
  /// The widest line by display width, laid out once to size the sideways scroll.
  let longest: String
  let line: Int?
  @ScaledMetric(relativeTo: .caption) private var gutter: CGFloat = 36
  @State private var widest: CGFloat = 0

  init(text: String, line: Int?) {
    let lines = fileLines(text)
    self.lines = lines
    self.longest = lines.max { displayWidth($0) < displayWidth($1) } ?? ""
    self.line = line
  }

  var body: some View {
    GeometryReader { geo in
      ScrollViewReader { proxy in
        ScrollView([.horizontal, .vertical]) {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, code in
              // Figma C7: the numbers in the hint colour, a gap, then the code.
              HStack(spacing: 12) {
                Text("\(index + 1)").frame(width: gutter, alignment: .trailing).foregroundStyle(Color.textHint)
                Text(code).foregroundStyle(Color.textPrimary).fixedSize().padding(.trailing, 16)
              }
              .frame(minWidth: geo.size.width, maxWidth: .infinity, minHeight: 20, alignment: .leading)
              .id(index + 1)
            }
          }
          .font(.mono(.caption))
          .frame(width: max(widest + gutter + 12, geo.size.width), alignment: .leading)
          // Shorter than the screen, it starts at the top (a two-way scroll view centres what it holds).
          .frame(minHeight: geo.size.height, alignment: .top)
          .background(alignment: .topLeading) {
            // The widest line lays itself out once, so the sideways scroll reaches every line's end.
            Text(longest).font(.mono(.caption)).lineLimit(1).fixedSize().hidden()
              .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widest = $0 }
          }
        }
        .onAppear { if let line { proxy.scrollTo(line, anchor: .center) } }
      }
    }
  }
}
