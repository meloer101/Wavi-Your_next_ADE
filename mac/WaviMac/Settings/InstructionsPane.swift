// 设置 · 指令 (PRD F27, Figma 139E; src/renderer/settings/InstructionsPane.tsx, instructions-model.ts): the user-level
// instruction file of each installed agent, edited in place — the one agent config file Wavi writes, and only when the
// user types here. No save button: the text is written 500 ms after the last keystroke and at once when the editor goes
// away (another row, another section, the window closed, the app quitting). A write the disk refuses is kept and shown
// again with 保存失败 when the row is opened again, then written with the next edit. A change on disk replaces the
// text unless an edit is still to be written. Reading, writing and watching are WaviCore's InstructionFileService.
import AppKit
import SwiftUI
import WaviCore
import WaviKit

/// The app's one InstructionFileService: paths from `HOME` and the agents installed now.
enum InstructionsService {
  static let shared = InstructionFileService(detect: {
    let found = await AgentDetection.detect().agents
    return WaviKit.AgentAvailability(
      agents: Dictionary(uniqueKeysWithValues: CliAgent.allCases.map { ($0, found.contains($0)) }), adapters: [:])
  })
  /// The settings window's editor: one watch, one set of shown paths.
  static let owner = "settings"
}

struct InstructionsPane: View {
  @State private var rows: [InstructionFileRow] = []
  @State private var selected: String?
  @FocusState private var listFocused: Bool

  private var row: InstructionFileRow? { rows.first { $0.path == selected } ?? rows.first }

  var body: some View {
    SettingsPane(title: "指令") {
      HStack(alignment: .top, spacing: 12) {
        list
          .frame(width: 240)
          .frame(maxHeight: .infinity, alignment: .top)
          .background(Color(nsColor: SettingsColors.group), in: .rect(cornerRadius: 12))
        Group {
          if let row, let agent = row.agents.first {
            // A new editor per file: its pending write and its undo history never reach another file.
            InstructionEditor(agent: agent, listedPath: row.path) { exists in setExists(row.path, exists) }
              .id(row.path)
          } else {
            Color.clear
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: SettingsColors.group), in: .rect(cornerRadius: 12))
      }
      // The window's height less the title and the margins (139E: 628 in a 720 window).
      .containerRelativeFrame(.vertical) { height, _ in max(height - 92, 280) }
    }
    .task { rows = await InstructionsService.shared.list() }
    #if DEBUG
      .onChange(of: rows.map { "\($0.path) | \($0.exists ? "" : String(ui: "未创建"))" }, initial: true) {
        _, lines in SettingsPanesProbe.instructionRows = lines
      }
      .onAppear {
        SettingsPanesProbe.selectInstruction = { path in
          selected = path
          listFocused = true
        }
      }
    #endif
  }

  private var list: some View {
    VStack(spacing: 0) {
      ForEach(rows, id: \.path) { item in
        InstructionRow(row: item, selected: item.path == row?.path) {
          selected = item.path
          listFocused = true
        }
      }
    }
    .padding(4)
    .focusable()
    .focusEffectDisabled()
    .focused($listFocused)
    .onKeyPress(keys: [.upArrow, .downArrow]) { press in
      guard let row, let index = rows.firstIndex(of: row), !rows.isEmpty else { return .ignored }
      let delta = press.key == .upArrow ? -1 : 1
      selected = rows[(index + delta + rows.count) % rows.count].path
      return .handled
    }
  }

  private func setExists(_ path: String, _ exists: Bool) {
    guard let index = rows.firstIndex(where: { $0.path == path }), rows[index].exists != exists else { return }
    rows[index].exists = exists
  }
}

/// One file: the marks of every agent that reads it, their names joined with 、, 未创建 when there is no file yet.
private struct InstructionRow: View {
  let row: InstructionFileRow
  let selected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        HStack(spacing: 2) {
          ForEach(row.agents, id: \.self) { AgentMark(agent: AgentMarkKind(.agent($0))) }
        }
        Text(verbatim: row.agents.map(\.spec.label).joined(separator: String(ui: "、")))
          .font(.system(size: 13))
          .foregroundStyle(selected ? .primary : .secondary)
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        if !row.exists {
          Text("未创建")
            .font(.system(size: 12))
            .foregroundStyle(.tertiary)
        }
      }
      .padding(.horizontal, 12)
      .frame(height: 32)
      .background(.primary.opacity(selected ? 0.08 : 0), in: .rect(cornerRadius: 6))
      .contentShape(.rect)
    }
    .buttonStyle(.stateRow(radius: 6))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// The file's path, 保存失败 / 读取失败 beside it, and its text.
private struct InstructionEditor: View {
  let agent: CliAgent
  let listedPath: String
  let onExists: (Bool) -> Void
  @State private var model: InstructionEditorModel?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        Text(verbatim: model?.path ?? listedPath)
          .font(.system(size: 11, design: .monospaced))
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
        if let error = model?.error {
          HStack(spacing: 4) {
            StatusGlyph(status: .error, size: 11)
            Text(error == .saveFailed ? "保存失败" : "读取失败")
              .font(.system(size: 12))
              .foregroundStyle(.red)
          }
          .accessibilityElement(children: .combine)
        }
        Spacer(minLength: 0)
      }
      TextEditor(text: text)
        .font(.system(size: 12, design: .monospaced))
        .lineSpacing(6)
        .scrollContentBackground(.hidden)
        .disabled(model?.text == nil)
        .accessibilityLabel(Text(verbatim: model?.path ?? listedPath))
    }
    .padding(.leading, 16)
    .padding(.trailing, 8)
    .padding(.top, 16)
    .padding(.bottom, 8)
    .task {
      let model = InstructionEditorModel(agent: agent, listedPath: listedPath, onExists: onExists)
      self.model = model
      await model.start()
    }
    .onDisappear { model?.leave() }
    #if DEBUG
      .onChange(of: model?.path ?? listedPath, initial: true) { _, path in SettingsPanesProbe.instructionPath = path }
    #endif
  }

  private var text: Binding<String> {
    Binding {
      model?.text ?? ""
    } set: { typed in
      model?.edit(typed)
    }
  }
}

/// One editor's file: read after its watch starts, written through InstructionAutosave.
@MainActor
@Observable
final class InstructionEditorModel {
  enum Failure { case saveFailed, readFailed }

  /// The file read, which may be another than the list named (a Codex override created since).
  private(set) var path: String
  /// Nil until the file is read, and for good when it cannot be: then nothing is typed over it.
  private(set) var text: String?
  private(set) var error: Failure?
  let agent: CliAgent
  @ObservationIgnored private let onExists: (Bool) -> Void
  @ObservationIgnored private var autosave: InstructionAutosave!
  @ObservationIgnored private var quitObserver: (any NSObjectProtocol)?
  @ObservationIgnored private var left = false

  init(agent: CliAgent, listedPath: String, onExists: @escaping (Bool) -> Void) {
    self.agent = agent
    path = listedPath
    self.onExists = onExists
    autosave = InstructionAutosave(agent: agent) { [weak self] failed in
      self?.error = failed ? .saveFailed : nil
    } write: { text in
      let result = try? await InstructionsService.shared.write(
        owner: InstructionsService.owner, agent: agent.rawValue, text: text)
      guard case .written(let exists) = result else { return false }
      // Not through self: the write sent on leaving answers after this editor is gone, and the list still shows the row.
      onExists(exists)
      return true
    }
  }

  func start() async {
    guard !left else { return }
    let service = InstructionsService.shared
    let agent = agent
    // Watched before the read, so no change falls between them.
    Self.watching = self
    await Self.serially {
      try? await service.watch(owner: InstructionsService.owner, agent: agent.rawValue) { change in
        Task { @MainActor [weak self] in self?.changed(change) }
      }
    }.value
    // After any write the previous editor sent on leaving has answered, so a refused text is here by now.
    await InstructionAutosave.leaving?.value
    guard !left else { return }
    do {
      let content = try await service.read(owner: InstructionsService.owner, agent: agent.rawValue)
      guard !left else { return }
      path = content.path
      onExists(content.exists)
      let kept = autosave.restore()
      text = kept ?? content.text
      if kept != nil { error = .saveFailed }
    } catch {
      self.error = .readFailed
    }
    // Quitting the app unmounts nothing.
    quitObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.autosave.flushAtQuit() }
    }
  }

  func edit(_ next: String) {
    guard text != nil, next != text else { return }
    text = next
    autosave.edit(next)
  }

  private func changed(_ change: InstructionFileChange) {
    guard !left, change.agent == agent else { return }
    onExists(change.exists)
    if autosave.pending { return }
    text = change.text
    error = nil
  }

  /// The editor goes away: what is waiting is written, the watch stops.
  func leave() {
    guard !left else { return }
    left = true
    autosave.leave()
    if let quitObserver { NotificationCenter.default.removeObserver(quitObserver) }
    // The next editor's watch replaces this one; only the last editor to go stops it.
    guard Self.watching === self else { return }
    Self.watching = nil
    Self.serially { await InstructionsService.shared.unwatch(owner: InstructionsService.owner) }
  }

  /// The editor whose watch is the window's.
  private static weak var watching: InstructionEditorModel?
  private static var queue: Task<Void, Never>?

  /// Watch and unwatch run in the order they were asked for, whichever of two editors' tasks runs first.
  @discardableResult
  private static func serially(_ operation: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
    let previous = queue
    let next = Task {
      await previous?.value
      await operation()
    }
    queue = next
    return next
  }
}

/// When 设置 · 指令 writes (instructions-model.ts `createAutosave`): 500 ms after the last edit, at once when the editor
/// goes away, and whether content another writer put on disk may replace what the editor shows.
@MainActor
final class InstructionAutosave {
  static let delay = Duration.milliseconds(500)
  /// Text the disk refused as its editor went away, for the next editor of that agent.
  private static var unsaved: [CliAgent: String] = [:]
  /// The write the last editor sent as it went away.
  private(set) static var leaving: Task<Void, Never>?

  private final class Draft {
    let text: String
    init(_ text: String) { self.text = text }
  }

  private let agent: CliAgent
  private let onResult: (Bool) -> Void
  private let write: (String) async -> Bool
  private var draft: Draft?
  private var timer: Task<Void, Never>?

  init(agent: CliAgent, onResult: @escaping (Bool) -> Void, write: @escaping (String) async -> Bool) {
    self.agent = agent
    self.onResult = onResult
    self.write = write
  }

  /// Whether an edit is not on disk yet: waiting, being written, or refused. Content from outside is then ignored.
  var pending: Bool { draft != nil }

  func edit(_ text: String) {
    draft = Draft(text)
    timer?.cancel()
    timer = Task { [weak self] in
      try? await Task.sleep(for: Self.delay)
      guard !Task.isCancelled else { return }
      self?.send(leaving: false)
    }
  }

  /// The editor goes away: writes what is waiting, and keeps it if refused.
  func leave() {
    if let sent = send(leaving: true) { Self.leaving = sent }
  }

  /// Takes up the text an earlier editor could not write, as an edit still to be written; nil when there is none.
  func restore() -> String? {
    guard let kept = Self.unsaved[agent] else { return nil }
    draft = Draft(kept)
    return kept
  }

  /// The app is quitting: what is waiting is written before it exits (a second at most).
  func flushAtQuit() {
    timer?.cancel()
    guard let text = draft?.text else { return }
    let agent = agent
    let done = DispatchSemaphore(value: 0)
    Task.detached {
      _ = try? await InstructionsService.shared.write(
        owner: InstructionsService.owner, agent: agent.rawValue, text: text)
      done.signal()
    }
    _ = done.wait(timeout: .now() + 1)
  }

  @discardableResult
  private func send(leaving: Bool) -> Task<Void, Never>? {
    timer?.cancel()
    timer = nil
    guard let sending = draft else { return nil }
    let agent = agent
    return Task {
      let ok = await write(sending.text)
      // Only the latest edit's own write settles it: an earlier one may be followed by others still on their way.
      if ok && draft === sending {
        draft = nil
        Self.unsaved[agent] = nil
      }
      if !ok && leaving { Self.unsaved[agent] = sending.text }
      onResult(!ok)
    }
  }
}
