// ⌘F 在终端中查找 (Figma 140G; the Electron app's TerminalSearch.tsx): a bar over the shown session's terminal — the
// search field, which match of how many, ‹ › and 完成 — with a hairline under it. Typing searches from the newest
// output up; ↵ or ‹ goes to the match above (older output), ⇧↵ or › to the one below, round at the ends; Esc or 完成
// closes it and gives the keyboard back to the terminal. ⌘F again while it is open puts the keyboard back in the field.
import AppKit
import SwiftUI

/// Which session's terminal has the find bar open (one per window).
@MainActor
@Observable
final class TerminalFind {
  private(set) var session: String?
  /// What is searched for; kept while the bar is closed, as the Electron bar keeps it.
  var query = ""
  /// Counts the ⌘F presses: each one puts the keyboard in the field.
  private(set) var focusToken = 0

  func open(_ id: String) {
    session = id
    focusToken &+= 1
  }

  func close() {
    guard let id = session else { return }
    dismiss()
    focusTerminalView(id)
  }

  /// Closes it without moving the keyboard (another session was shown).
  func dismiss() {
    guard let id = session else { return }
    session = nil
    clearTerminalFind(id)
  }
}

struct TerminalFindBar: View {
  let session: String
  @Environment(TerminalFind.self) private var find
  /// Which match is selected, from 1; 0 with none.
  @State private var index = 0
  @State private var count = 0

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        FindField(
          text: Bindable(find).query, focusToken: find.focusToken, step: { step(backwards: $0) },
          close: { find.close() }
        )
        .frame(width: 280, height: 24)
        if !find.query.isEmpty {
          Text(verbatim: count == 0 ? "0" : "\(index) / \(count)")
            .font(.system(size: 13).monospacedDigit())
            .foregroundStyle(.secondary)
        }
        Button {
          step(backwards: true)
        } label: {
          Image(systemName: "chevron.left").frame(width: 24)
        }
        .help(Text("上一个"))
        .accessibilityLabel(Text("上一个"))
        Button {
          step(backwards: false)
        } label: {
          Image(systemName: "chevron.right").frame(width: 24)
        }
        .help(Text("下一个"))
        .accessibilityLabel(Text("下一个"))
        Spacer(minLength: 0)
        Button("完成") { find.close() }
      }
      .controlSize(.regular)
      .padding(.horizontal, 12)
      // 140G: the field 12 under the bar's top and 11 over its hairline.
      .frame(height: 47)
      Divider()
    }
    .padding(.top, 5)
    .walkFrame("find-bar:\(session)")
    // A short pause after typing: counting reads the whole scrollback.
    .task(id: find.query) {
      let text = find.query
      if !text.isEmpty { try? await Task.sleep(for: .milliseconds(120)) }
      guard !Task.isCancelled else { return }
      search(text)
    }
    .onDisappear { clearTerminalFind(session) }
  }

  /// A new query: from the newest output up, the last match is the first found.
  private func search(_ text: String) {
    clearTerminalFind(session)
    count = terminalMatchCount(session, text)
    index = count > 0 && findInTerminal(session, text, backwards: true) ? count : 0
  }

  /// The match above or below the selected one. The count is read again: output may have come meanwhile.
  private func step(backwards: Bool) {
    let query = find.query
    guard !query.isEmpty else { return }
    count = terminalMatchCount(session, query)
    guard count > 0, findInTerminal(session, query, backwards: backwards) else {
      index = 0
      return
    }
    if backwards {
      index = index <= 1 ? count : index - 1
    } else {
      index = index >= count ? 1 : index + 1
    }
    index = min(index, count)
  }
}

/// The system's search field (the magnifier, the clear button, the focus ring); ↵ / ⇧↵ step, Esc closes.
private struct FindField: NSViewRepresentable {
  @Binding var text: String
  let focusToken: Int
  let step: (_ backwards: Bool) -> Void
  let close: () -> Void

  func makeNSView(context: Context) -> NSSearchField {
    let field = NSSearchField()
    field.placeholderString = String(ui: "在终端中查找")
    field.delegate = context.coordinator
    field.sendsSearchStringImmediately = true
    field.sendsWholeSearchString = false
    field.target = context.coordinator
    field.action = #selector(Coordinator.changed(_:))
    return field
  }

  func updateNSView(_ field: NSSearchField, context: Context) {
    context.coordinator.parent = self
    if field.stringValue != text { field.stringValue = text }
    if context.coordinator.focused != focusToken {
      context.coordinator.focused = focusToken
      // Once the field is in its window.
      DispatchQueue.main.async {
        field.window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
      }
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

  @MainActor
  final class Coordinator: NSObject, NSSearchFieldDelegate {
    var parent: FindField
    var focused = -1

    init(parent: FindField) { self.parent = parent }

    @objc func changed(_ field: NSSearchField) {
      if parent.text != field.stringValue { parent.text = field.stringValue }
    }

    func controlTextDidChange(_ note: Notification) {
      guard let field = note.object as? NSSearchField else { return }
      changed(field)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      // Keys an input method is composing with stay with it.
      guard !textView.hasMarkedText() else { return false }
      switch selector {
      case #selector(NSResponder.insertNewline(_:)):
        parent.step(!(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false))
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        parent.close()
        return true
      default:
        return false
      }
    }
  }
}
