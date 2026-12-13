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
      .background(.fill.quinary, in: .rect(cornerRadius: 6))
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .help(Text(verbatim: path))
    .contextMenu {
      Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
  }
}

/// One file's change: a hairline box, its path and +N −M on top, added and removed lines tinted.
struct DiffBlockView: View {
  let diff: FileDiffState

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Text(verbatim: diff.path)
        Text(verbatim: "+\(diff.added)").foregroundStyle(.green)
        Text(verbatim: "−\(diff.removed)").foregroundStyle(.red)
      }
      .lineLimit(1)
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      ForEach(Array(diff.lines.enumerated()), id: \.offset) { _, line in
        DiffLineView(line: line)
      }
    }
    .font(ChatFont.code)
    .padding(.bottom, 4)
    .frame(maxWidth: .infinity, alignment: .leading)
    .clipShape(.rect(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
  }
}

/// A diff line: context, added (green 12 %) or removed (red 12 %); its sign in a three-character column.
private struct DiffLineView: View {
  let line: String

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
      Text(verbatim: sign == "-" ? "−" : String(sign))
        .foregroundStyle(tint ?? Color(nsColor: .tertiaryLabelColor))
        .frame(width: 22, alignment: .leading)
      Text(verbatim: String(line.dropFirst()))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 8)
    .frame(minHeight: 16)
    .background((tint ?? .clear).opacity(0.12))
    .accessibilityElement(children: .combine)
  }
}

/// The agent's task list: 任务 and how many are done, then each task with its status glyph.
struct TaskListView: View {
  let todos: [TodoState]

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
    .chatBodyFont()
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
  /// 13 pt text on 19 pt lines.
  static let bodySpacing: CGFloat = 3
  static let code = Font.system(size: 12, design: .monospaced)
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
