// The GUI session's composer (src/renderer/gui/Composer.tsx, Figma 138A `Composer`): a glass panel over the
// transcript's bottom; the attachments waiting to go, the text, then 添加附件 · model · reasoning effort · mode, the
// context ring and send (stop while a turn runs).
import AppKit
import SwiftUI

struct ComposerView: View {
  let sessionID: String
  let agent: AgentMarkKind
  @Environment(ChatStore.self) private var chats
  @Environment(\.colorScheme) private var colorScheme

  private var session: ChatSession { chats.session(sessionID) }

  var body: some View {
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
      ComposerEditor(text: text, placeholder: String(localized: "回复"), actions: actions)
        .padding(.horizontal, 7)
        .padding(.bottom, 4)
      HStack(spacing: 2) {
        Button(action: pickFiles) {
          Image(systemName: "plus").frame(width: 28, height: 28).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(Text("添加附件"))
        if session.models.isEmpty {
          // Before the agent lists its models (or one that lists none): its mark alone.
          AgentMark(agent: agent).padding(.horizontal, 8)
        } else {
          ComposerPicker(
            title: "模型", selection: pick(\.picks.model, session.choose(model:)),
            options: session.models.map { ($0.value, $0.label) }
          ) {
            AgentMark(agent: agent)
            Text(verbatim: session.models.first { $0.value == session.picks.model }?.label ?? session.picks.model)
          }
        }
        // Only a picker with a choice to make (gui-chat.ts `composerPickers`).
        if session.efforts.count > 1 {
          ComposerPicker(
            title: "推理强度", selection: pick(\.picks.effort, session.choose(effort:)),
            options: session.efforts.map { ($0, String(localized: Effort.title($0))) }
          ) {
            Image(systemName: "gauge.with.needle")
            Text(Effort.title(session.picks.effort))
          }
        }
        if session.modes.count > 1 {
          ModePicker(selection: pick(\.picks.mode, session.choose(mode:)), modes: session.modes)
        }
        Spacer(minLength: 0)
        ContextRing(used: session.contextUsed)
          .padding(.trailing, 8)
        SendButton(busy: session.busy, empty: session.draft.isEmpty) {
          if session.busy { session.stop() } else { session.send() }
        }
      }
      .chatBodyFont()
    }
    .padding(.horizontal, 10)
    .padding(.top, 14)
    .padding(.bottom, 10)
    // Figma's dark glass (kit layer 「Fill + Shadow」: black 67 % at 67 %) is darker than the system's regular glass;
    // the system glass with black at 50 % over it measures as Figma's (field 19 vs 38 without it, 1440 × 900).
    .background(Color.black.opacity(colorScheme == .dark ? 0.5 : 0), in: .rect(cornerRadius: 20))
    .glassEffect(.regular, in: .rect(cornerRadius: 20))
  }

  private var text: Binding<String> {
    let session = session
    return Binding {
      session.draft.text
    } set: {
      session.draft.text = $0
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
    return ComposerActions(
      send: { session.send() },
      busy: { session.busy },
      stop: { session.stop() },
      attach: { session.attach($0) })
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

/// A borderless picker in the composer: its label, then a menu with the options under their title.
private struct ComposerPicker<Label: View>: View {
  let title: LocalizedStringResource
  @Binding var selection: String
  let options: [(value: String, label: String)]
  @ViewBuilder let label: Label

  var body: some View {
    Menu {
      Picker(selection: $selection) {
        ForEach(options, id: \.value) { option in Text(verbatim: option.label).tag(option.value) }
      } label: {
        Text(title)
      }
      .pickerStyle(.inline)
    } label: {
      PickerLabel { label }
    }
    .menuStyle(.button)
    // Plain keeps the label as drawn (mark, title, chevron); a borderless menu button flattens it to title and image.
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
  }
}

/// 模式: the permission levels and plan, each with its mark.
private struct ModePicker: View {
  @Binding var selection: ModeChoice
  let modes: [ModeChoice]

  var body: some View {
    Menu {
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
    } label: {
      PickerLabel {
        Image(systemName: selection.symbol)
        Text(selection.title)
      }
    }
    .menuStyle(.button)
    // Plain keeps the label as drawn (mark, title, chevron); a borderless menu button flattens it to title and image.
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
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

/// A file waiting in the composer: a picture as a 64 pt thumbnail, any other file by its name; × takes it out.
private struct AttachmentChip: View {
  let attachment: AttachmentState
  let remove: () -> Void

  var body: some View {
    Group {
      if attachment.image, let image = NSImage(contentsOfFile: attachment.path) {
        Image(nsImage: image)
          .resizable()
          .scaledToFill()
          .frame(width: 64, height: 64)
          .clipShape(.rect(cornerRadius: 8))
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
    .buttonStyle(.borderless)
    .accessibilityLabel(Text("移除 \(attachment.name)"))
  }
}
