// The GUI session's composer (src/renderer/gui/Composer.tsx, Figma 138A `Composer`, 147D / 147I / 147J / 147K): a
// glass panel over the transcript's bottom; the attachments waiting to go, the text, then 添加附件 · model (tiles by
// family, `ModelPanel`) · reasoning effort (a slider, `EffortPanel`) · mode (with 快速 and Ultracode under it), the
// context ring and send (stop while a turn runs). Typing `/` opens the agent's commands and skills above it; a sent message flies from its first line.
import AppKit
import SwiftUI
import WaviKit

struct ComposerView: View {
  let sessionID: String
  let agent: AgentMarkKind
  @Environment(ChatStore.self) private var chats
  @Environment(PromptStore.self) private var prompts
  @Environment(\.colorScheme) private var colorScheme
  /// Where the text view is. Made once the composer is on screen: a class instance as `@State`'s initial value differs
  /// every time the chat makes this view, which runs it again each time (ROADMAP P14).
  @State private var anchor: ComposerAnchor?
  /// The `/` query the menu was closed on (⎋); it opens again once the query changes.
  @State private var dismissed: String?
  /// The highlighted entry of the `/` menu, for the query it was moved on.
  @State private var menuAt: (query: String?, index: Int) = (nil, 0)

  private var session: ChatSession { chats.session(sessionID) }

  /// Figma 147D: 命令, then Skills, matching what follows the `/`; empty when the menu is shut.
  private var groups: [SlashGroup] {
    guard let query = GuiFeed.slashQuery(session.draft.text), query != dismissed else { return [] }
    return GuiFeed.slashGroups(GuiChat.matchCommands(session.commands, query))
  }

  private var menuIndex: Int {
    menuAt.query == GuiFeed.slashQuery(session.draft.text) ? menuAt.index : 0
  }

  var body: some View {
    #if DEBUG
      let _ = SwitchCounts.note(.composer)
    #endif
    let groups = groups
    VStack(spacing: 8) {
      if !groups.isEmpty {
        SlashMenu(groups: groups, index: menuIndex) {
          menuAt = (GuiFeed.slashQuery(session.draft.text), $0)
        } pick: {
          pick($0)
        }
      }
      composer
    }
    .onAppear { if anchor == nil { anchor = ComposerAnchor() } }
    // This session's card went (answered by a click, or dropped while it held the keyboard): the keyboard comes back
    // here, unless something else holds it — another pane's card included.
    .onChange(of: prompts.composerFocusRequests(sessionID)) {
      let anchor = anchor
      let session = sessionID
      DispatchQueue.main.async {
        guard let view = anchor?.view, let window = view.window else { return }
        let holder = window.firstResponder
        if holder == nil || holder === window || PromptKeyView.holds(holder, session: session) {
          window.makeFirstResponder(view)
        }
      }
    }
  }

  private var composer: some View {
    VStack(alignment: .leading, spacing: 6) {
      if !session.draft.attachments.isEmpty {
        ScrollView(.horizontal) {
          HStack(spacing: 6) {
            ForEach(session.draft.attachments) { attachment in
              AttachmentChip(attachment: attachment) { session.detach(attachment) }
            }
          }
          .padding(.horizontal, 7)
        }
        .scrollIndicators(.hidden)
      }
      ComposerEditor(text: text, placeholder: placeholder, actions: actions)
        .padding(.horizontal, 7)
        .padding(.bottom, 4)
      HStack(spacing: 2) {
        Button(action: pickFiles) {
          Image(systemName: "plus").frame(width: 28, height: 28).contentShape(.circle)
        }
        .buttonStyle(.stateIcon)
        .help(Text("添加附件"))
        if session.models.isEmpty && !session.switchesAgent {
          // Before the agent lists its models (or one that lists none): its mark alone.
          AgentMark(agent: agent).padding(.horizontal, 8)
        } else {
          ModelMenu(session: session, agent: agent)
        }
        // Only a picker with a choice to make (gui-chat.ts `composerPickers`).
        if session.efforts.count > 1 {
          EffortMenu(session: session)
        }
        if session.modes.count > 1 || session.picks.fast != nil || session.picks.ultracode != nil {
          ModePicker(
            selection: pick(\.picks.mode, session.choose(mode:)), modes: session.modes,
            fast: session.picks.fast.map { _ in Self.toggle(session, \.picks.fast, session.choose(fast:)) },
            ultracode: session.picks.ultracode.map { _ in
              Self.toggle(session, \.picks.ultracode, session.choose(ultracode:))
            })
        }
        Spacer(minLength: 0)
        ContextRing(used: session.contextUsed)
          .padding(.trailing, 8)
        SendButton(busy: session.busy, empty: session.draft.isEmpty || session.switching) {
          if session.busy { session.stop() } else { session.send(from: anchor?.firstLine) }
        }
      }
      .chatBodyFont()
    }
    .padding(.horizontal, 10)
    .padding(.top, 14)
    .padding(.bottom, 10)
    .composerGlass(colorScheme)
  }

  /// Figma 147K: 「想做什么？」 before the first message, 「回复」 after.
  private var placeholder: String { session.isEmpty ? String(ui: "想做什么？") : String(ui: "回复") }

  private var text: Binding<String> {
    let session = session
    return Binding {
      session.draft.text
    } set: {
      session.draft.text = $0
    }
  }

  /// A switch the agent may take away while its menu is open: off once it has gone.
  static func toggle(_ session: ChatSession, _ key: KeyPath<ChatSession, Bool?>, _ choose: @escaping (Bool) -> Void)
    -> Binding<Bool>
  {
    Binding {
      session[keyPath: key] ?? false
    } set: {
      choose($0)
    }
  }

  /// A picker's value; a choice goes through `choose` (shown at once, then set on the agent).
  private func pick<Value>(_ key: KeyPath<ChatSession, Value>, _ choose: @escaping (Value) -> Void) -> Binding<Value> {
    let session = session
    return Binding {
      session[keyPath: key]
    } set: {
      choose($0)
    }
  }

  private var actions: ComposerActions {
    let session = session
    let anchor = anchor
    let matches = groups.flatMap(\.commands)
    let index = menuIndex
    let query = GuiFeed.slashQuery(session.draft.text)
    return ComposerActions(
      send: { session.send(from: anchor?.firstLine) },
      busy: { session.busy },
      stop: { session.stop() },
      attach: { session.attach($0) },
      card: { [prompts, sessionID] key in prompts.composerKey(sessionID, key) },
      menu: { key in
        guard !matches.isEmpty else { return false }
        switch key {
        case .up: menuAt = (query, GuiFeed.stepIndex(index, -1, matches.count))
        case .down: menuAt = (query, GuiFeed.stepIndex(index, 1, matches.count))
        case .pick: pick(matches[min(max(index, 0), matches.count - 1)])
        case .close: dismissed = query
        }
        return true
      },
      markdown: true,
      anchor: anchor,
      session: sessionID)
  }

  /// A `/` entry picked: the draft becomes `/name `, its argument to follow.
  private func pick(_ command: GuiCommand) {
    session.draft.text = GuiFeed.pickCommand(command)
  }

  /// 添加附件: the system's open panel, any files.
  private func pickFiles() {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    let session = session
    panel.begin { response in
      guard response == .OK else { return }
      session.attach(panel.urls.map { AttachmentState(path: $0.path) })
    }
  }
}

/// Reasoning effort in the same words for every agent (gui-chat.ts `effortLabel`); a level not listed keeps its name.
enum Effort {
  static func title(_ value: String) -> LocalizedStringResource {
    switch value.lowercased() {
    case "minimal": "最低"
    case "low": "低"
    case "medium": "中"
    case "high": "高"
    case "xhigh": "更高"
    case "max": "最高"
    default: "\(value)"
    }
  }
}

/// 模式: the permission levels and plan, each with its mark.
private struct ModePicker: View {
  @Binding var selection: ModeChoice
  let modes: [ModeChoice]
  /// Figma 147J: the switches under the modes, when the agent has them.
  let fast: Binding<Bool>?
  let ultracode: Binding<Bool>?

  var body: some View {
    Menu {
      if modes.count > 1 {
        Picker(selection: $selection) {
          ForEach(modes) { mode in
            Label {
              Text(mode.title)
            } icon: {
              Image(systemName: mode.symbol)
            }.tag(mode)
          }
        } label: {
          Text("模式")
        }
        .pickerStyle(.inline)
      }
      if fast != nil || ultracode != nil {
        Divider()
        if let fast {
          Toggle(isOn: fast) { Label("快速", systemImage: "bolt") }
        }
        if let ultracode {
          Toggle(isOn: ultracode) {
            Label {
              Text(verbatim: "Ultracode")
            } icon: {
              Image(systemName: "umbrella")
            }
          }
        }
      }
    } label: {
      PickerLabel {
        Image(systemName: selection.symbol)
        Text(selection.title)
      }
    }
    .menuStyle(.button)
    // Plain keeps the label as drawn (mark, title, chevron); a borderless menu button flattens it to title and image.
    .buttonStyle(.stateChip)
    .menuIndicator(.hidden)
    .fixedSize()
  }
}

/// The model picker's chip: the agent's mark and the model in use; a click opens the tiles (PRD F23 v1.362).
struct ModelMenu: View {
  let session: ChatSession
  let agent: AgentMarkKind
  @State private var open = false

  var body: some View {
    Button {
      open.toggle()
    } label: {
      PickerLabel {
        AgentMark(agent: agent)
        if let label = session.models.first(where: { $0.value == session.picks.model })?.label
          ?? (session.picks.model.isEmpty ? nil : session.picks.model)
        {
          Text(verbatim: label)
        } else {
          Text("默认")
        }
      }
    }
    .buttonStyle(.stateChip)
    .fixedSize()
    .help(Text("模型"))
    .background(alignment: .leading) {
      PickerAnchor().popover(isPresented: $open, arrowEdge: .top) { ModelPanel(session: session) }
    }
  }
}

/// The reasoning effort chip: its gauge and level; a click opens the slider (PRD F23 v1.362).
private struct EffortMenu: View {
  let session: ChatSession
  @State private var open = false

  var body: some View {
    Button {
      open.toggle()
    } label: {
      PickerLabel {
        Image(systemName: "gauge.with.needle")
        Text(Effort.title(session.picks.effort))
      }
    }
    .buttonStyle(.stateChip)
    .fixedSize()
    .help(Text("推理强度"))
    .background(alignment: .leading) {
      PickerAnchor().popover(isPresented: $open, arrowEdge: .top) {
        EffortPanel(levels: session.efforts, picked: session.picks.effort) { session.choose(effort: $0) }
      }
    }
  }
}

/// Figma 147D: the `/` menu over the composer — 命令, then Skills; each entry its name, argument hint and description.
/// ↑↓ move (from the text field), ⏎ / ⇥ or a click picks, ⎋ closes it.
private struct SlashMenu: View {
  let groups: [SlashGroup]
  let index: Int
  let hover: (Int) -> Void
  let pick: (GuiCommand) -> Void

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(groups, id: \.start) { group in
            Group {
              if group.skills { Text(verbatim: "Skills") } else { Text("命令") }
            }
            .font(.system(size: 11))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 2)
            ForEach(Array(group.commands.enumerated()), id: \.element.name) { offset, command in
              row(command, group.start + offset)
            }
          }
        }
        .padding(.vertical, 6)
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(maxHeight: 280)
      .fixedSize(horizontal: false, vertical: true)
      .onChange(of: index) { proxy.scrollTo(index) }
    }
    .background(.background, in: .rect(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
    .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
  }

  private func row(_ command: GuiCommand, _ at: Int) -> some View {
    HStack(spacing: 8) {
      Text(verbatim: "/\(command.name)").fontWeight(.medium)
      if let hint = command.argumentHint, !hint.isEmpty {
        Text(verbatim: hint).foregroundStyle(.tertiary)
      }
      Text(verbatim: command.description).foregroundStyle(.secondary).lineLimit(1)
      Spacer(minLength: 0)
    }
    .font(.system(size: 13))
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(at == index ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
    .padding(.horizontal, 4)
    .contentShape(.rect)
    .id(at)
    .onHover { if $0 { hover(at) } }
    .onTapGesture { pick(command) }
  }
}

/// Figma 147K: 「让我们在 <project> 中开工吧」 over the composer of a session with nothing said yet. With other projects
/// in the workspace the project is a pop-up (⌃⌄): picking one moves the session to its main worktree.
struct WelcomeLine: View {
  let session: ChatSession

  var body: some View {
    // The sentence in the language's own order, the project set apart where it falls.
    // Trimmed: the HStack spacing is the only gap, and an empty side (English ends on the project) takes no slot,
    // so the line stays centred.
    let parts = String(ui: "让我们在 \("\u{1}") 中开工吧").components(separatedBy: "\u{1}")
      .map { $0.trimmingCharacters(in: .whitespaces) }
    HStack(spacing: 8) {
      if let first = parts.first, !first.isEmpty { Text(verbatim: first) }
      if switchable {
        Button {
          popUp(NSApp.currentEvent)
        } label: {
          chip
        }
        .buttonStyle(.stateChip)
        .help(Text("切换项目"))
      } else {
        chip
      }
      if parts.count > 1, !parts[1].isEmpty { Text(verbatim: parts[1]) }
    }
    .font(.system(size: 20, weight: .semibold))
    .lineLimit(1)
    .frame(maxWidth: .infinity)
  }

  private var switchable: Bool { session.projectChoices.count > 1 && session.backend != nil }

  private var chip: some View {
    HStack(spacing: 6) {
      Text(verbatim: session.project ?? "")
      if switchable {
        Image(systemName: "chevron.up.chevron.down")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.secondary)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 2)
    .background(.fill.quinary, in: .rect(cornerRadius: 8))
    .contentShape(.rect(cornerRadius: 8))
  }

  private func popUp(_ event: NSEvent?) {
    guard let event, let view = event.window?.contentView else { return }
    Self.menu(session).popUp(positioning: nil, at: view.convert(event.locationInWindow, from: nil), in: view)
  }

  /// The workspace's projects in the sidebar's order, ✓ on the session's (the check reads it too).
  static func menu(_ session: ChatSession) -> NSMenu {
    let menu = ClosureMenu()
    for choice in session.projectChoices {
      menu.add(choice.name) { session.switchProject(choice) }.state = choice.projectId == session.projectId ? .on : .off
    }
    return menu
  }
}

/// Where a chip's popover points: its icon, which stays put while the text after it changes with the pick (anchored
/// on the whole chip, the open popover slid sideways at each pick).
private struct PickerAnchor: View {
  var body: some View {
    // The chip's 8 of padding, the icon's 16 and as much again: its centre is the icon's.
    Color.clear.frame(width: 32)
  }
}

private struct PickerLabel<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    HStack(spacing: 4) {
      content
      Image(systemName: "chevron.up.chevron.down")
        .font(.system(size: 9, weight: .semibold))
        .foregroundStyle(.secondary)
    }
    .foregroundStyle(.primary)
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .contentShape(.capsule)
  }
}

/// How much of the context window the conversation uses, as a ring.
private struct ContextRing: View {
  let used: Double

  private var percent: Int { Int((min(max(used, 0), 1) * 100).rounded()) }

  var body: some View {
    ZStack {
      Circle().stroke(.quaternary, lineWidth: 2)
      if used > 0 {
        Circle().trim(from: 0, to: min(used, 1))
          .stroke(.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
          .rotationEffect(.degrees(-90))
      }
    }
    .frame(width: 12, height: 12)
    .padding(2)
    .help(Text("context 已用 \(percent)%"))
    .accessibilityElement()
    .accessibilityLabel(Text("context 已用 \(percent)%"))
  }
}

/// Send, or stop while a turn runs; send is off while there is nothing to send.
private struct SendButton: View {
  let busy: Bool
  let empty: Bool
  let action: () -> Void
  @Environment(\.colorScheme) private var colorScheme

  /// Figma's tinted glass (#0091FF through the kit's blend layers) draws a deeper blue on dark than the accent does;
  /// the tints are set so the system's prominent glass measures as Figma (dark (15, 66, 178), light (0, 144, 254)).
  private var tint: Color {
    colorScheme == .dark
      ? Color(red: 20 / 255, green: 80 / 255, blue: 190 / 255) : Color(red: 0, green: 160 / 255, blue: 1)
  }

  var body: some View {
    Button(action: action) {
      // White in both schemes, as Figma 138A; left to the prominent glass it took a light tint of the button's blue.
      Image(systemName: busy ? "stop.fill" : "arrow.up")
        .font(.system(size: 12, weight: .bold))
        .foregroundStyle(.white)
        .frame(width: 16, height: 16)
    }
    .buttonStyle(.glassProminent)
    .buttonBorderShape(.circle)
    .tint(tint)
    .disabled(!busy && empty)
    .help(busy ? Text("停止 ⎋") : Text("发送 ↵"))
    .accessibilityLabel(busy ? Text("停止") : Text("发送"))
  }
}

/// A file waiting in the composer: a picture as a 64 pt thumbnail (decoded off the main thread, `ChatImages`) that
/// opens the preview among the composer's own pictures (Composer.tsx, PRD F23 v1.258), any other file by its name; ×
/// takes it out.
private struct AttachmentChip: View {
  let attachment: AttachmentState
  let remove: () -> Void
  @Environment(\.showImage) private var showImage

  var body: some View {
    Group {
      if attachment.image {
        Button {
          showImage?(attachment.path)
        } label: {
          Thumbnail(path: attachment.path, size: 64)
        }
        .buttonStyle(.plain)  // plain: the thumbnail fills the button; it opens the image preview
        .accessibilityLabel(Text("预览图片 \(attachment.name)"))
        .overlay(alignment: .topTrailing) { removeButton.padding(3) }
      } else {
        HStack(spacing: 4) {
          Image(systemName: "document").font(.system(size: 11))
          Text(verbatim: attachment.name).font(ChatFont.code).lineLimit(1)
          removeButton
        }
        .padding(.leading, 6)
        .padding(.trailing, 4)
        .padding(.vertical, 3)
        .background(.fill.quinary, in: .rect(cornerRadius: 6))
      }
    }
    .help(Text(verbatim: attachment.path))
  }

  private var removeButton: some View {
    Button(action: remove) {
      Image(systemName: "xmark.circle.fill").font(.system(size: 12)).symbolRenderingMode(.hierarchical)
    }
    .buttonStyle(.stateIcon)
    .accessibilityLabel(Text("移除 \(attachment.name)"))
  }
}

extension View {
  /// The composer's glass, also the prompt cards' (Figma 138A / 138C2 / 138D2). Figma's dark glass (kit layer 「Fill +
  /// Shadow」: black 67 % at 67 %) is darker than the system's regular glass: black at 50 % under it measures as Figma's
  /// (field 19 vs 38 without it, 1440 × 900); its light glass is a shade darker than the system's (#F2–#F7 against
  /// #FA–#FC), black at 2.5 %. Figma's dark edge is a light rim (#4A at the top, #3E at the bottom, against the system
  /// glass's #29 / #1F): white at 15 %.
  func composerGlass(_ scheme: ColorScheme) -> some View {
    let shape = RoundedRectangle(cornerRadius: 20)
    return background(Color.black.opacity(scheme == .dark ? 0.5 : 0.025), in: shape)
      .glassEffect(.regular, in: shape)
      .overlay {
        if scheme == .dark { shape.strokeBorder(.white.opacity(0.15), lineWidth: 1).allowsHitTesting(false) }
      }
  }
}
