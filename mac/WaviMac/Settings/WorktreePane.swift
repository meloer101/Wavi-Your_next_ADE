// 设置 · Worktree (Figma 139C; src/renderer/settings/WorktreePane.tsx): where new port blocks start (folders that have a
// block keep it; the store clamps the number to 1024–65000), and whether a worktree archives itself once its merge chain
// reaches 归档 (PRD F15). Both live in settings.json (`ports.base`, `archive.afterMerge`).
import SwiftUI
import WaviKit

struct WorktreePane: View {
  @State private var file = SettingsFile.shared

  var body: some View {
    SettingsPane(title: "Worktree") {
      SettingsGroup(title: "端口") {
        SettingsRow(label: "起始端口") {
          PortField(value: file.settings.portBase) { base in
            Task { await file.update(Self.patch("ports", "base", .number(base))) }
          }
        }
      }
      SettingsGroup(title: "归档") {
        SettingsRow(label: "合并后自动归档") {
          Toggle("合并后自动归档", isOn: archiveAfterMerge).toggleStyle(.switch)
        }
      }
    }
    .task { await file.load() }
    #if DEBUG
      .onAppear { SettingsPanesProbe.setArchive = { archiveAfterMerge.wrappedValue = $0 } }
    #endif
  }

  private var archiveAfterMerge: Binding<Bool> {
    Binding {
      file.settings.archiveAfterMerge
    } set: { on in
      Task { await file.update(Self.patch("archive", "afterMerge", .bool(on))) }
    }
  }

  /// `{ section: { key: value } }`, the shape updateSettings takes.
  static func patch(_ section: String, _ key: String, _ value: OrderedJSON) -> OrderedJSON {
    .object(JSONObject([(section, .object(JSONObject([(key, value)])))]))
  }
}

/// The first port: digits only, at most five; written on Return or when the field loses focus, put back on Esc. The
/// stepper moves it a block (10 ports) at a time.
struct PortField: View {
  let value: Double
  let commit: (Double) -> Void
  @State private var draft: String?
  @FocusState private var focused: Bool

  private var shown: String { draft ?? OrderedJSON.number(value).stringify() }

  var body: some View {
    HStack(spacing: 2) {
      TextField("起始端口", text: text)
        .textFieldStyle(.plain)
        .multilineTextAlignment(.trailing)
        .monospacedDigit()
        .frame(width: 44)
        .focused($focused)
        .onSubmit { save() }
        .onKeyPress(.escape) {
          guard draft != nil else { return .ignored }
          draft = nil
          return .handled
        }
        .onChange(of: focused) { _, now in if !now { save() } }
        #if DEBUG
          // Made again with each stored value: save() compares with the value of the body it came from.
          .onChange(of: value, initial: true) {
            SettingsPanesProbe.submitPort = { typed in
              text.wrappedValue = typed
              save()
            }
          }
        #endif
      Stepper(
        "起始端口",
        onIncrement: { step(10) },
        onDecrement: { step(-10) }
      )
      .labelsHidden()
    }
    .padding(.leading, 8)
    .padding(.vertical, 2)
    .background(.fill.tertiary, in: .rect(cornerRadius: 6))
  }

  private var text: Binding<String> {
    Binding {
      shown
    } set: { typed in
      let digits = String(typed.filter(\.isASCII).filter(\.isNumber).prefix(5))
      // The field hands back what it shows when Return ends the edit, before the store's update arrives: that echo of
      // the old value is no edit. Taken as one, leaving the field saved it over the value just typed.
      draft = draft == nil && digits == shown ? nil : digits
    }
  }

  private func save() {
    defer { draft = nil }
    guard let typed = draft, !typed.isEmpty, let next = Double(typed), next != value else { return }
    commit(next)
  }

  private func step(_ delta: Double) {
    draft = nil
    let next = min(max(value + delta, AppSettings.portBaseRange.lowerBound), AppSettings.portBaseRange.upperBound)
    if next != value { commit(next) }
  }
}
