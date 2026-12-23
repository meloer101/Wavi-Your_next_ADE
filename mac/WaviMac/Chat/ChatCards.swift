// The transcript's fixed-shape parts (Figma 「macos设计体系」 3 · Wavi 组件, as 138A uses them): a file chip, a file's
// diff, the agent's task list (src/renderer/gui/DiffBlock.tsx, Todos.tsx).
import AppKit
import SwiftUI

/// A file named in the conversation: opens it, and shows it in Finder from its menu.
struct FileChip: View {
  let path: String

  private var url: URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }

  var body: some View {
    Button {
      NSWorkspace.shared.open(url)
    } label: {
      HStack(spacing: 4) {
        Image(systemName: "document").font(.system(size: 11))
        Text(verbatim: (path as NSString).lastPathComponent).font(ChatFont.code)
      }
      .padding(.leading, 6)
      .padding(.trailing, 8)
      .padding(.vertical, 3)
      .background(Color(nsColor: .yourBubbleFill), in: .rect(cornerRadius: 6))
      .contentShape(.rect)
    }
    .buttonStyle(StateButtonStyle(shape: .rounded(6)))
    .help(Text(verbatim: path))
    .contextMenu {
      Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
  }
}

/// One file's change (PRD v1.351, Figma 157 ⑤ A): a hairline box whose 32 pt top line is the folder (quiet), the file's
/// name and +N −M; under a hairline, each line with its number, its sign and a whole-line tint. With `open`, the top
/// line folds and unfolds the lines.
struct DiffBlockView: View {
  let diff: FileDiffState
  var open: Binding<Bool>? = nil
  @Environment(\.chatSize) private var chatSize

  private var shown: Bool { open?.wrappedValue ?? true }

  var body: some View {
    let s = ChatSize.points(chatSize)
    VStack(alignment: .leading, spacing: 0) {
      if let open {
        Button {
          open.wrappedValue.toggle()
        } label: {
          header(s).contentShape(.rect)
        }
        .buttonStyle(.stateQuiet)
      } else {
        header(s)
      }
      if shown {
        Divider()
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(diff.lines.enumerated()), id: \.offset) { i, line in
            DiffLineView(
              line: line, number: i < diff.numbers.count ? diff.numbers[i] : nil, numbered: !diff.numbers.isEmpty,
              size: s)
          }
        }
        .padding(.vertical, 4)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .clipShape(.rect(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
  }

  private func header(_ s: CGFloat) -> some View {
    let name = (diff.path as NSString).lastPathComponent
    let folder = String(diff.path.dropLast(name.count))
    return HStack(spacing: 8) {
      (Text(verbatim: folder).foregroundStyle(.tertiary) + Text(verbatim: name).fontWeight(.medium))
        .font(.system(size: ChatType.small(s)))
        .lineLimit(1)
        .truncationMode(.head)
      Text(verbatim: "+\(diff.added)").foregroundStyle(.green).font(
        .system(size: ChatType.caption(s), design: .monospaced))
      Text(verbatim: "−\(diff.removed)").foregroundStyle(.red).font(
        .system(size: ChatType.caption(s), design: .monospaced))
      Spacer(minLength: 0)
      if open != nil {
        Image(systemName: "chevron.right")
          .font(.system(size: 9, weight: .semibold))
          .foregroundStyle(.tertiary)
          .rotationEffect(.degrees(shown ? 90 : 0))
      }
    }
    .padding(.horizontal, 12)
    .frame(height: 32)
  }
}

/// A diff line: its number, its sign in a three-character column, the code; added lines on green 13 %, removed on red
/// 14 % (Figma 157 ⑤ A).
private struct DiffLineView: View {
  let line: String
  let number: Int?
  /// The diff gives numbers: their column is drawn.
  let numbered: Bool
  let size: CGFloat

  private var sign: Character { line.first ?? " " }
  private var tint: Color? {
    switch sign {
    case "+": .green
    case "-": .red
    default: nil
    }
  }

  var body: some View {
    HStack(spacing: 0) {
      if numbered {
        Text(verbatim: number.map(String.init) ?? "")
          .font(.system(size: ChatType.caption(size) - 1, design: .monospaced))
          .foregroundStyle(.tertiary)
          .frame(width: 30, alignment: .leading)
      }
      Text(verbatim: sign == "-" ? "−" : String(sign))
        .foregroundStyle(tint ?? Color(nsColor: .tertiaryLabelColor))
        .frame(width: 22, alignment: .leading)
      Text(verbatim: String(line.dropFirst()))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .font(.system(size: ChatType.caption(size), design: .monospaced))
    .lineLimit(1)
    .padding(.horizontal, 12)
    .frame(minHeight: 20)
    .background((tint ?? .clear).opacity(sign == "-" ? 0.14 : 0.13))
    .accessibilityElement(children: .combine)
  }
}

/// The agent's task list: 任务 and how many are done, then each task with its status glyph.
struct TaskListView: View {
  let todos: [TodoState]
  @Environment(\.chatSize) private var chatSize

  private var done: Int { todos.count { $0.status == .completed } }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Text("任务").fontWeight(.semibold)
        Text(verbatim: "\(done) / \(todos.count)").foregroundStyle(.secondary)
      }
      .frame(minHeight: 18)
      ForEach(todos, id: \.self) { todo in
        HStack(spacing: 8) {
          StatusGlyph(status: todo.glyph)
          Text(verbatim: todo.text).foregroundStyle(todo.textStyle)
        }
        .frame(minHeight: 18)
      }
    }
    .font(.system(size: ChatType.small(ChatSize.points(chatSize))))
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.fill.quinary, in: .rect(cornerRadius: 12))
  }
}

extension TodoState {
  /// The session status glyph of the same meaning: done, running (in progress), idle (not started).
  fileprivate var glyph: SessionStatus {
    switch status {
    case .completed: .done
    case .inProgress: .running
    case .pending: .idle
    }
  }

  /// In progress in the primary colour, done in the tertiary one.
  fileprivate var textStyle: HierarchicalShapeStyle {
    switch status {
    case .completed: .tertiary
    case .inProgress: .primary
    case .pending: .secondary
    }
  }
}

/// The transcript's two type styles (Figma `Wavi/Transcript/Regular`, `Wavi/Code/Regular`; code in SF Mono, the system's
/// monospaced face). The body is `chatBodyFont()`, which takes 设置 · 外观's 字重.
enum ChatFont {
  /// The user's messages: 3 pt between lines at 对话 · 行高's default, moved by as much as the setting moves the agent's
  /// body lines (`ChatType.bodyLine`).
  static func bodySpacing(_ s: CGFloat, _ ratio: Double) -> CGFloat {
    max(0, 3 + ChatType.bodyLine(s, ratio) - ChatType.bodyLine(s, ChatLineHeight.standard))
  }
  static let code = Font.system(size: 12, design: .monospaced)
}

/// The agent's words' type scale (PRD v1.351, Figma 159 「默认排版规格」): every size, line and gap follows the body size
/// S (设置 · 外观's 对话字号, 14 by default), so the user's size keeps the whole scale in step.
enum ChatType {
  /// Body lines: S × 对话 · 行高 (1.65 by default: 23 at 14).
  static func bodyLine(_ s: CGFloat, _ ratio: Double) -> CGFloat {
    (s * CGFloat(ChatLineHeight.valid(ratio))).rounded()
  }
  /// Tables, callout titles, the lines of steps and thinking: S − 1 on S + 6 (13 / 20).
  static func small(_ s: CGFloat) -> CGFloat { s - 1 }
  static func smallLine(_ s: CGFloat) -> CGFloat { s + 6 }
  /// Code: S − 1.5 on the small lines (12.5 / 20).
  static func mono(_ s: CGFloat) -> CGFloat { s - 1.5 }
  /// A code block's language, times, a command's code: S − 2 (12).
  static func caption(_ s: CGFloat) -> CGFloat { s - 2 }
  /// H1 / H2 / H3 and below: S + 6, S + 2, S (20 / 16 / 14) on 28 / 24 / 22.
  static func heading(_ level: Int, _ s: CGFloat) -> CGFloat { level == 1 ? s + 6 : level == 2 ? s + 2 : s }
  static func headingLine(_ level: Int, _ s: CGFloat) -> CGFloat { level == 1 ? s + 14 : level == 2 ? s + 10 : s + 8 }
  /// Between blocks S; before a heading S + 8, after it 6.
  static func block(_ s: CGFloat) -> CGFloat { s }
  static func beforeHeading(_ s: CGFloat) -> CGFloat { s + 8 }
  static let afterHeading: CGFloat = 6
  /// A panel's corner (tables, callouts, code blocks) and padding.
  static let panelRadius: CGFloat = 10
  static let panelPadding = EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)

  /// SwiftUI's `lineSpacing` for `line`-pt lines of `size`-pt text: what is left after the system face's own line.
  static func spacing(_ size: CGFloat, line: CGFloat) -> CGFloat {
    let font = NSFont.systemFont(ofSize: size)
    return max(0, line - (font.ascender - font.descender + font.leading).rounded())
  }
}

extension View {
  /// The transcript's body type (`Wavi/Transcript/Regular`, 13 pt at the default) at 设置 · 外观's 字重 and 对话字号;
  /// redrawn when either changes.
  func chatBodyFont() -> some View { modifier(ChatBodyFont()) }
}

private struct ChatBodyFont: ViewModifier {
  @Environment(\.chatWeight) private var weight
  @Environment(\.chatSize) private var size

  func body(content: Content) -> some View {
    #if DEBUG
      ChatFontProbe.drawn[weight, default: 0] += 1
    #endif
    return content.font(.system(size: ChatSize.points(size), weight: ChatWeight.font(weight)))
  }
}

extension View {
  /// The user's message lines (`ChatFont.bodySpacing`) at 设置 · 外观's 对话字号 and 行高.
  func chatMessageLineSpacing() -> some View { modifier(ChatMessageLineSpacing()) }
}

private struct ChatMessageLineSpacing: ViewModifier {
  @Environment(\.chatSize) private var size
  @Environment(\.chatLineHeight) private var ratio

  func body(content: Content) -> some View {
    content.lineSpacing(ChatFont.bodySpacing(ChatSize.points(size), ratio))
  }
}

extension View {
  /// The user's and the agent's messages (PRD v1.318): `chatBodyFont()`'s size and weight in 对话's 英文字体 / 中文字体.
  func chatMessageFont() -> some View { modifier(ChatMessageFont(points: nil, weight: nil)) }

  /// A heading in the agent's message: its own size and weight in 对话's 英文字体 / 中文字体.
  func chatMessageFont(points: CGFloat, weight: NSFont.Weight) -> some View {
    modifier(ChatMessageFont(points: points, weight: weight))
  }
}

private struct ChatMessageFont: ViewModifier {
  let points: CGFloat?
  let weight: NSFont.Weight?
  @Environment(\.chatWeight) private var chatWeight
  @Environment(\.chatSize) private var size
  @Environment(\.chatLatinFont) private var latin
  @Environment(\.chatCJKFont) private var cjk

  func body(content: Content) -> some View {
    #if DEBUG
      ChatFontProbe.drawn[chatWeight, default: 0] += 1
      ChatFontProbe.messages["\(latin)|\(cjk)", default: 0] += 1
    #endif
    return content.font(
      ChatTypeface.font(
        latin: latin, cjk: cjk, size: points ?? ChatSize.points(size), weight: weight ?? ChatWeight.nsFont(chatWeight)))
  }
}

#if DEBUG
  /// How many views drew the chat body at each weight, and the messages in each `英文|中文` font pair: what
  /// SettingsCheck reads after changing 字重 or 对话's fonts.
  @MainActor
  enum ChatFontProbe {
    static var drawn: [Int: Int] = [:]
    static var messages: [String: Int] = [:]
  }
#endif
