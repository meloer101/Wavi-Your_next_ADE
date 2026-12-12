// The right panel's view per session (PRD F17; src/renderer/state/workspace.ts `rightPanelBySession`,
// `lastRightPanel`): each session remembers the view it had open (or none), so switching sessions brings back that
// session's panel; ⇧⌘B opens the view shown last on any session (files at first). Saved in workspace.json's
// `rightPanelBySession` / `lastRightPanel` (and `rightPanel` for the active session, which older builds read); a closed
// session's entry goes with it. Only the main window has the panel (F20 · 多窗口).
import SwiftUI
import WaviKit

@MainActor
@Observable
final class InspectorPanels {
  static let shared = InspectorPanels()

  /// The open view by session; a session missing here has the panel closed.
  private(set) var bySession: [String: InspectorView] = [:]
  /// What ⇧⌘B opens on a session with the panel closed.
  private(set) var last: InspectorView = .files
  /// A link or another view asked for a view: the window shows `session` (when given) first, then the view.
  private(set) var request: Request?

  struct Request: Equatable {
    var serial: Int
    var session: String?
    var view: InspectorView
  }

  /// The workspace the choices are read from and saved to (TerminalFileInput.connect sets it).
  @ObservationIgnored var store: WorkspaceStore? {
    didSet { follow() }
  }
  /// `-WaviInspector`'s view and session, kept over the saved choices read after it.
  @ObservationIgnored private var launched: (view: InspectorView, session: String?)?

  /// Reads the saved choices once the workspace is read.
  private func follow() {
    guard let store else { return }
    if store.loaded { return load(store.file) }
    withObservationTracking {
      _ = store.loaded
    } onChange: {
      Task { @MainActor [weak self] in self?.follow() }
    }
  }

  /// The saved choices of the workspace's sessions (`restoredRightPanels`).
  private func load(_ file: WorkspaceFile) {
    var next: [String: InspectorView] = [:]
    for entry in file.restoredRightPanels.entries {
      if let view = InspectorView(rawValue: entry.value.rawValue) { next[entry.key] = view }
    }
    bySession = next
    last = file.lastRightPanel.flatMap { InspectorView(rawValue: $0.rawValue) } ?? .files
    if let launched { launch(launched.view, on: launched.session) }
  }

  func view(_ session: String) -> InspectorView? { session.isEmpty ? nil : bySession[session] }

  /// Opens `view` on the session, or closes its panel with nil (`setRightPanel`); an open view becomes the last one.
  func set(_ session: String, _ view: InspectorView?) {
    guard !session.isEmpty, bySession[session] != view else { return }
    bySession[session] = view
    if let view { last = view }
    save()
  }

  /// `-WaviInspector <view>`: the launch's view on the session shown first.
  func launch(_ view: InspectorView, on session: String?) {
    launched = (view, session)
    last = view
    if let session, !session.isEmpty { bySession[session] = view }
  }

  /// Asks the main window for `view`, `session` shown first (nil: the session on screen).
  func show(_ view: InspectorView, session: String?) {
    request = Request(serial: (request?.serial ?? 0) + 1, session: session, view: view)
  }

  /// Before the workspace is read (`-WaviInspector` sets a view at launch) nothing is saved: the empty choices would
  /// overwrite the saved ones, which `load` reads next.
  private func save() {
    guard let store, store.loaded, !store.isPreview else { return }
    let live = Set(store.file.sessions.map(\.id))
    bySession = bySession.filter { live.contains($0.key) }
    store.noteRightPanels(bySession.mapValues(\.rawValue), last: last.rawValue)
  }

  #if DEBUG
    /// The checks start from nothing remembered.
    func reset() {
      launched = nil
      bySession = [:]
      last = .files
      request = nil
    }
  #endif
}

/// MainWindow's answer to InspectorPanels' `request`: the session first, then the view on it.
struct InspectorRequests: ViewModifier {
  @Binding var inspector: InspectorView?
  @Binding var selectedTab: String
  @Binding var selection: SidebarSelection?

  func body(content: Content) -> some View {
    content
      .onChange(of: InspectorPanels.shared.request) { _, request in
        guard let request else { return }
        if let session = request.session, session != selectedTab {
          selectedTab = session
          selection = .session(session)
        }
        inspector = request.view
      }
  }
}
