// The right panel's view per session (PRD F17; src/renderer/state/workspace.ts `rightPanelBySession`,
// `lastRightPanel`): each session remembers the view it had open (or none), so switching sessions brings back that
// session's panel; ⇧⌘B opens the view shown last on any session (files at first). Saved in workspace.json's
// `rightPanelBySession` / `lastRightPanel` (and `rightPanel` for the active session, which older builds read); a closed
// session's entry goes with it. Every window has the panel (ROADMAP N6 G2): a session is shown in one window at a time,
// so the choices by session are each window's own.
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
  /// A view was opened or closed since launch (`set`): `-WaviInspector` no longer applies.
  @ObservationIgnored private var chosen = false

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
    applyLaunch()
  }

  func view(_ session: String) -> InspectorView? { session.isEmpty ? nil : bySession[session] }

  /// Opens `view` on the session, or closes its panel with nil (`setRightPanel`); an open view becomes the last one.
  func set(_ session: String, _ view: InspectorView?) {
    guard !session.isEmpty, bySession[session] != view else { return }
    bySession[session] = view
    chosen = true
    if let view { last = view }
    save()
  }

  /// `-WaviInspector <view>`: the launch's view on the session shown first. MainWindow calls it at its first init and
  /// for every session shown after: until a view is chosen (`set`), it follows the shown session; after that it
  /// changes nothing, or it would put the launch's view back over the one opened since (a PR page's 浏览器 view went
  /// back to 文件).
  func launch(_ view: InspectorView, on session: String?) {
    guard !chosen else { return }
    launched = (view, session)
    applyLaunch()
  }

  private func applyLaunch() {
    guard let launched else { return }
    last = launched.view
    if let session = launched.session, !session.isEmpty { bySession[session] = launched.view }
  }

  /// Asks for `view`, `session` shown first (nil: the session on screen): the window showing the session answers, else
  /// the one with the keyboard (AppWindows.panelWindow).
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

/// A window's answer to InspectorPanels' `request`: the session first, then the view on it. A closure, not bindings
/// to the shown session, which would run this on every switch (ROADMAP P14).
struct InspectorRequests: ViewModifier {
  /// Shows the session (when there is one and it is not shown), then opens the right panel on the view (nil closes it).
  let open: (_ session: String?, _ view: InspectorView?) -> Void
  /// Whether this window answers a request for the session (AppWindows.panelWindow).
  let answers: (_ session: String?) -> Bool

  func body(content: Content) -> some View {
    content
      .onChange(of: InspectorPanels.shared.request) { _, request in
        guard let request, answers(request.session) else { return }
        open(request.session, request.view)
      }
  }
}
