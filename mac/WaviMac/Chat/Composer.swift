// The GUI session's composer (src/renderer/gui/Composer.tsx, Figma 138A `Composer`): a glass panel over the
// transcript's bottom; the attachments waiting to go, the text, then 添加附件 · model · reasoning effort · mode, the
// context ring and send (stop while a turn runs).
import AppKit
import SwiftUI

struct ComposerView: View {
  let sessionID: String
  let agent: AgentMarkKind
  @Environment(ChatStore.self) private var chats

  private var session: ChatSessionState { chats.session(sessionID) }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if !session.draft.attachments.isEmpty {
        ScrollView(.horizontal) {
          HStack(spacing: 6) {
            ForEach(session.draft.attachments) { attachment in
              AttachmentChip(attachment: attachment) { chats.detach(sessionID, attachment) }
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
        ComposerPicker(title: "模型", selection: pick(\.model), options: session.models.map { ($0.value, $0.label) }) {
          AgentMark(agent: agent)
          Text(verbatim: session.models.first { $0.value == session.picks.model }?.label ?? session.picks.model)
        }
        ComposerPicker(
          title: "推理强度", selection: pick(\.effort),
          options: session.efforts.map { ($0, String(localized: Effort.title($0))) }
        ) {
          Image(systemName: "gauge.with.needle")
          Text(Effort.title(session.picks.effort))
        }
        ModePicker(selection: pick(\.mode))
        Spacer(minLength: 0)
        ContextRing(used: session.contextUsed)
          .padding(.trailing, 8)
        SendButton(busy: session.busy, empty: session.draft.isEmpty) {
          if session.busy { chats.stop(sessionID) } else { chats.send(sessionID) }
        }
      }
      .font(ChatFont.body)
    }
    .padding(.horizontal, 10)
    .padding(.top, 14)
    .padding(.bottom, 10)
    .glassEffect(.regular, in: .rect(cornerRadius: 20))
  }

  private var text: Binding<String> {
    Binding {
      chats.session(sessionID).draft.text
    } set: { value in
      chats.update(sessionID) { $0.draft.text = value }
    }
  }

  private func pick<Value>(_ key: WritableKeyPath<PicksState, Value>) -> Binding<Value> {
    Binding {
      chats.session(sessionID).picks[keyPath: key]
    } set: { value in
      chats.update(sessionID) { $0.picks[keyPath: key] = value }
    }
  }

  private var actions: ComposerActions {
    let id = sessionID
    let chats = chats
    return ComposerActions(
      send: { chats.send(id) },
      stop: { chats.stop(id) },
      recall: { chats.session(id).draft.text.isEmpty ? chats.lastMessage(id) : nil },
      attach: { chats.attach(id, $0) })
  }

  /// 添加附件: the system's open panel, any files.
  private func pickFiles() {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    let id = sessionID
    let chats = chats
    panel.begin { response in
      guard response == .OK else { return }
      chats.attach(id, panel.urls.map { AttachmentState(path: $0.path) })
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

  var body: some View {
    Menu {
      Picker(selection: $selection) {
        ForEach(ModeChoice.allCases) { mode in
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

  var body: some View {
    Button(action: action) {
      Image(systemName: busy ? "stop.fill" : "arrow.up")
        .font(.system(size: 12, weight: .bold))
        .frame(width: 16, height: 16)
    }
    .buttonStyle(.glassProminent)
    .buttonBorderShape(.circle)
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
