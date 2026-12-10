// Listening ports of the sessions' terminals (PRD F14), the app side of src/main/browser/ports.ts and index.ts: one
// PortScanner over every workspace session whose terminal process runs (AppShell.tsx watches all of them, so the tags
// are current wherever they show), told when those change (a session added or closed, a process started or ended). A
// listener is ended only after a confirm, and only when a fresh scan still finds that pid listening in that session
// (index.ts `endListener`).
import AppKit
import Observation
import WaviCore
import WaviKit

@MainActor
@Observable
final class SessionPorts {
  @ObservationIgnored private var scanner: PortScanner?
  @ObservationIgnored private weak var store: WorkspaceStore?
  @ObservationIgnored private weak var terminals: Terminals?
  @ObservationIgnored private var sessionKey = ""

  /// The session's latest scan, sorted by port; empty when it listens on nothing or was not scanned yet.
  func ports(_ sessionId: String) -> [ListeningPort] { scanner?.portsOf(sessionId) ?? [] }

  /// For as long as the window runs: the scan follows the workspace's sessions and the daemon's processes. Nothing is
  /// scanned in the preview.
  func follow(_ store: WorkspaceStore, _ terminals: Terminals, run: @escaping PortScanner.Run = PortScanner.systemTool)
  {
    guard !store.isPreview, scanner == nil else { return }
    self.store = store
    self.terminals = terminals
    scanner = PortScanner(roots: { [weak self] in self?.roots() ?? [] }, run: run)
    observe()
  }

  /// The workspace's CLI sessions whose process runs (not the right panel's shells, not GUI agents).
  private func roots() -> [PortScanner.Root] {
    guard let store, let terminals, case .ready(let daemon) = terminals.phase else { return [] }
    let sessions = Set(store.file.sessions.filter { !$0.gui }.map(\.id))
    return daemon.running.filter { sessions.contains($0.id) }.map { ($0.id, Int32($0.pid)) }
  }

  private func observe() {
    guard let store, let terminals else { return }
    withObservationTracking {
      _ = store.shell
      _ = terminals.phase
    } onChange: { [weak self] in
      Task { @MainActor in self?.observe() }
    }
    if case .ready(let daemon) = terminals.phase, daemon.onRunningChanged == nil {
      daemon.onRunningChanged = { [weak self] in self?.scanner?.rootsChanged() }
    }
    let key = store.file.sessions.map(\.id).joined(separator: "\n")
    if key != sessionKey {
      sessionKey = key
      scanner?.rootsChanged()
    }
  }

  // MARK: - Actions

  /// A tag's click: the page in the browser (the built-in one is not native yet).
  func open(_ port: ListeningPort) {
    guard let url = URL(string: ListeningPorts.url(port)) else { return }
    NSWorkspace.shared.open(url)
  }

  /// 结束进程: asks first; after the sheet, the pid must still be a listener of this session (it may have exited and
  /// its pid been reused meanwhile).
  func end(_ sessionId: String, _ port: ListeningPort) async {
    guard let scanner, let entry = scanner.listener(session: sessionId, pid: port.pid) else { return }
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = String(localized: "结束监听 :\(entry.port) 的进程？")
    let label = entry.label.isEmpty ? String(localized: "进程") : entry.label
    alert.informativeText = String(localized: "\(label)（pid \(entry.pid)）会收到 SIGTERM。")
    alert.addButton(withTitle: String(localized: "结束进程")).hasDestructiveAction = true
    alert.addButton(withTitle: String(localized: "取消"))
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    await scanner.scanFresh()
    guard let again = scanner.listener(session: sessionId, pid: entry.pid),
      roots().contains(where: { $0.sessionId == sessionId })
    else { return }
    Darwin.kill(pid_t(again.pid), SIGTERM)
    Task { await scanner.scanFresh() }
  }
}
