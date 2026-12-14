// Your message in the transcript (src/renderer/gui/Feed.tsx `UserMessage`; Figma 138A, 147A–C, 147F, 98): the
// pictures sent with it as thumbnails and its other files as chips over the bubble; a long one folded to its first 10
// lines over 「展开」; ‹ 2 / 2 › under an edited one; time · copy · edit · rewind under it while the pointer is over it;
// edited in place (147C); flying in from the composer when it was just sent (98).
import AppKit
import SwiftUI
import WaviKit

struct UserMessageView: View {
  let user: UserItemState
  let session: ChatSession
  @State private var hovering = false
  @State private var flight: CGSize?
  @State private var faded = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.chatSize) private var chatSize

  private var pictures: [String] { user.files.filter(GuiAttachments.isImagePath) }
  private var others: [String] { user.files.filter { !GuiAttachments.isImagePath($0) } }
  private var readOnly: Bool { session.readOnly.contains(user.id) }
  private var editable: Bool { session.canEdit && !session.busy && !readOnly }

  var body: some View {
    HStack(spacing: 0) {
      // The bubble keeps at most 83 % of the 680 pt column (Figma 138A); the rest stays empty on its leading side.
      Spacer(minLength: 116)
      VStack(alignment: .trailing, spacing: 6) {
        if session.editing == user.id, !readOnly {
          InlineEdit(user: user, session: session)
        } else {
          if !pictures.isEmpty { ImageRow(paths: pictures, size: 64) }
          if !others.isEmpty {
            HStack(spacing: 6) {
              ForEach(others, id: \.self) { FileChip(path: $0) }
            }
          }
          if !user.text.isEmpty || user.files.isEmpty {
            FoldedBubble(id: user.id, text: user.text, session: session)
              .offset(flight ?? .zero)
              .opacity(faded ? 0 : 1)
              .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .global)
              } action: {
                land($0)
              }
          }
          if let branch = session.versions[user.id] { VersionSwitch(branch: branch, session: session) }
          actions
        }
      }
    }
    .onHover { hovering = $0 }
  }

  /// Figma 147A: time · copy · edit · rewind, right-aligned under the bubble.
  private var actions: some View {
    HStack(spacing: 8) {
      if user.at > 0 {
        Text(verbatim: ChatTime.clock(user.at)).font(.system(size: 11)).foregroundStyle(.tertiary)
      }
      CopyButton(text: user.text)
      if editable {
        ActionIcon(symbol: "pencil", label: "编辑") { session.editing = user.id }
        RewindButton(user: user, session: session)
      }
    }
    .frame(minHeight: 18)
    .opacity(hovering || ChatActions.shown ? 1 : 0)
  }

  /// Figma 98: the message just sent flies from where its first line was in the composer to where it lands (short
  /// ones; a long one fades in), once.
  private func land(_ frame: CGRect) {
    guard let launch = session.launch, launch.id == user.id, Date().timeIntervalSince(launch.at) < 5,
      let window = NSApp.keyWindow ?? NSApp.windows.first(where: \.isVisible), frame.height > 0
    else { return }
    session.launch = nil
    // The launch point is in screen coordinates (y up); the bubble's frame in the window's SwiftUI space (y down).
    let inWindow = window.convertPoint(fromScreen: launch.from)
    let from = GuiPoint(x: inWindow.x, y: window.frame.height - inWindow.y)
    let line = Double(ChatSize.lineHeight(chatSize))
    let to = GuiPoint(x: frame.minX + 12, y: frame.minY + 8)
    switch GuiFeed.flight(from: from, to: to, height: frame.height - 16, line: line, reduced: reduceMotion) {
    case .fly(let dx, let dy):
      flight = CGSize(width: dx, height: dy)
      withAnimation(.spring(duration: 0.42, bounce: 0.12)) { flight = .zero }
    case .fade:
      faded = true
      withAnimation(.easeOut(duration: 0.25)) { faded = false }
    }
  }
}

/// A small icon button of the message actions.
private struct ActionIcon: View {
  let symbol: String
  let label: LocalizedStringKey
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 12)).frame(width: 18, height: 18).contentShape(.rect)
    }
    .buttonStyle(.plain)
    .foregroundStyle(.secondary)
    .help(Text(label))
    .accessibilityLabel(Text(label))
  }
}

/// Figma 147B: 回退 — what can go back is asked of the agent when clicked; with one choice it goes at once, with more
/// they show as a menu at the button (回退对话和代码 · N 个文件, 只回退对话, 只回退代码).
private struct RewindButton: View {
  let user: UserItemState
  let session: ChatSession

  var body: some View {
    ActionIcon(symbol: "arrow.uturn.backward", label: "回退") {
      let event = NSApp.currentEvent
      Task { await rewind(at: event) }
    }
  }

  private func rewind(at event: NSEvent?) async {
    let choices = await session.backend?.rewindChoices(user.id) ?? [.conversation]
    if choices.isEmpty {
      session.notice = String(ui: "这条消息之后没有可以回退的")
      return
    }
    if choices.count == 1, let only = choices.first {
      await session.rewind(user.id, scope: only.scope)
      return
    }
    guard let event, let window = event.window, let view = window.contentView else { return }
    let menu = ClosureMenu()
    for choice in choices {
      let item = menu.add(RewindMenu.title(choice)) { [session, user] in
        Task { await session.rewind(user.id, scope: choice.scope) }
      }
      if let files = RewindMenu.files(choice) { item.badge = NSMenuItemBadge(string: String(ui: "\(files) 个文件")) }
    }
    menu.popUp(positioning: nil, at: view.convert(event.locationInWindow, from: nil), in: view)
  }
}

enum RewindMenu {
  static func title(_ choice: RewindChoice) -> String {
    switch choice {
    case .both: String(ui: "回退对话和代码")
    case .conversation: String(ui: "只回退对话")
    case .code: String(ui: "只回退代码")
    }
  }

  static func files(_ choice: RewindChoice) -> Int? {
    switch choice {
    case .both(let files), .code(let files): files
    case .conversation: nil
    }
  }
}

/// An NSMenu whose items run closures.
final class ClosureMenu: NSMenu {
  private var actions: [() -> Void] = []

  @discardableResult
  func add(_ title: String, _ action: @escaping () -> Void) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: #selector(run(_:)), keyEquivalent: "")
    item.target = self
    item.tag = actions.count
    actions.append(action)
    addItem(item)
    return item
  }

  @objc private func run(_ item: NSMenuItem) { actions[item.tag]() }
}

/// Figma 147A: ‹ 2 / 2 › — the versions of an edited message; an earlier one is drawn in its place, read-only.
private struct VersionSwitch: View {
  let branch: BranchSwitch
  let session: ChatSession

  var body: some View {
    HStack(spacing: 2) {
      step("chevron.left", "上一个版本", -1).disabled(branch.index == 0)
      Text(verbatim: "\(branch.index + 1) / \(branch.count)")
        .font(.system(size: 11))
        .monospacedDigit()
        .foregroundStyle(.secondary)
      step("chevron.right", "下一个版本", 1).disabled(branch.index == branch.count - 1)
    }
  }

  private func step(_ symbol: String, _ label: LocalizedStringKey, _ delta: Int) -> some View {
    Button {
      session.view(branch.messageId, branch.index + delta, users: session.userCount)
    } label: {
      Image(systemName: symbol).font(.system(size: 9, weight: .semibold)).frame(width: 16, height: 16)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .foregroundStyle(.secondary)
    .help(Text(label))
    .accessibilityLabel(Text(label))
  }
}

/// Figma 147F: the bubble; a message whose words would hide 3 lines or more past 10 (model.ts `foldsMessage`) opens
/// folded to its first 10, the last two fading, over 「展开 ⌄」; opened, 「收起 ⌃」 folds it again.
private struct FoldedBubble: View {
  let id: String
  let text: String
  let session: ChatSession
  @State private var height: CGFloat = 0
  @State private var oneLine: CGFloat = 0
  @State private var twoLines: CGFloat = 0

  /// A line as drawn (two lines less one), as Feed.tsx reads the CSS line height.
  private var line: CGFloat { max(twoLines - oneLine, 0) }
  /// SwiftUI lays no spacing under the last line, where CSS's line height has it: added back, the message is as tall as
  /// its lines.
  private var folds: Bool {
    GuiFeed.foldsMessage(height: height + max(twoLines - 2 * oneLine, 0), line: line, rows: GuiFeed.foldRows)
  }
  private var open: Bool { session.expanded.contains(id) }

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      words
        .frame(maxHeight: folds && !open ? line * CGFloat(GuiFeed.foldRows) : nil, alignment: .top)
        .clipped()
        .mask {
          if folds && !open {
            LinearGradient(
              stops: [.init(color: .black, location: 0.8), .init(color: .black.opacity(0.15), location: 1)],
              startPoint: .top, endPoint: .bottom)
          } else {
            Rectangle()
          }
        }
        // The words' own height, not cut by the fold.
        .background(alignment: .top) {
          ZStack(alignment: .topLeading) {
            words.onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: {
              height = $0
            }
            probe("A").onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: {
              oneLine = $0
            }
            probe("A\nA").onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: {
              twoLines = $0
            }
          }
          .hidden()
        }
      if folds {
        Button {
          if open { session.expanded.remove(id) } else { session.expanded.insert(id) }
        } label: {
          HStack(spacing: 3) {
            Text(open ? "收起" : "展开")
            Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .semibold))
          }
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .contentShape(.rect)
        }
        .buttonStyle(.plain)
      }
    }
    .padding(.vertical, 8)
    .padding(.horizontal, 12)
    .background(.fill.quinary, in: .rect(cornerRadius: 16))
  }

  private func probe(_ text: String) -> some View {
    Text(verbatim: text).chatMessageFont().lineSpacing(ChatFont.bodySpacing).fixedSize()
  }

  private var words: some View {
    Text(verbatim: text)
      .chatMessageFont()
      .lineSpacing(ChatFont.bodySpacing)
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
  }
}

/// Figma 147C: the message as text to change, in a box where the bubble was; ⏎ sends it in the original's place (what
/// came after it goes), ⎋ or 取消 cancels.
private struct InlineEdit: View {
  let user: UserItemState
  let session: ChatSession
  @State private var text: String
  @State private var sending = false
  @FocusState private var focused: Bool

  init(user: UserItemState, session: ChatSession) {
    self.user = user
    self.session = session
    _text = State(initialValue: user.text)
  }

  private var empty: Bool { user.files.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  var body: some View {
    VStack(alignment: .trailing, spacing: 8) {
      TextField("编辑消息", text: $text, axis: .vertical)
        .textFieldStyle(.plain)
        .chatBodyFont()
        .lineSpacing(ChatFont.bodySpacing)
        .focused($focused)
        .onSubmit(save)
        .onKeyPress(.escape) {
          session.editing = nil
          return .handled
        }
      HStack(spacing: 8) {
        Button("取消") { session.editing = nil }
          .disabled(sending)
        Button("发送", action: save)
          .buttonStyle(.borderedProminent)
          .disabled(sending || empty)
      }
      .controlSize(.small)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.background, in: .rect(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 1.5))
    .onAppear { focused = true }
  }

  private func save() {
    guard !sending, !empty else { return }
    sending = true
    Task {
      if await session.saveEdit(user.id, text: text) != nil { sending = false }
    }
  }
}

/// Pictures as thumbnails (Figma 71A / 147E); a click opens the image preview on that picture.
struct ImageRow: View {
  let paths: [String]
  var size: CGFloat = 64
  @Environment(\.showImage) private var showImage

  var body: some View {
    HStack(spacing: 6) {
      ForEach(Array(paths.enumerated()), id: \.offset) { _, path in
        Button {
          showImage?(path)
        } label: {
          Thumbnail(path: path, size: size)
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: (path as NSString).lastPathComponent))
      }
    }
  }
}

/// A picture's thumbnail; a file that is gone shows its name.
struct Thumbnail: View {
  let path: String
  let size: CGFloat
  /// Decoded off the main thread (`ChatImages`): the picture, or nothing once it turned out not to be one.
  @State private var loaded: (path: String, image: NSImage?)?

  var body: some View {
    Group {
      if let image = loaded?.path == path ? loaded?.image : ChatImages.cached(path, points: size) {
        Image(nsImage: image)
          .resizable()
          .scaledToFill()
          .frame(width: size, height: size)
          .clipShape(.rect(cornerRadius: 8))
          .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
      } else if loaded?.path == path {
        FileChip(path: path)
      } else {
        RoundedRectangle(cornerRadius: 8).fill(.fill.quinary).frame(width: size, height: size)
      }
    }
    .task(id: path) {
      let path = path
      loaded = (path, await ChatImages.load(path, points: size))
    }
  }
}

extension EnvironmentValues {
  /// Opens the image preview on a picture of the session (SessionDetail sets it).
  @Entry var showImage: ((String) -> Void)? = nil
  /// The session's folder, which a relative Markdown picture is read against (SessionDetail sets it).
  @Entry var chatFolder: String? = nil
}
