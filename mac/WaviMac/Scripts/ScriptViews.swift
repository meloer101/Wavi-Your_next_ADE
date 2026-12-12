// What a repository's scripts show (PRD F4): the strip under a session whose setup script failed or was not run
// (SetupStrip.tsx, Figma 144C), and the session toolbar's Run button (SessionHeader.tsx `RunButton`, Figma 144D / 144E).
import SwiftUI
import WaviCore
import WaviKit

/// Under the session's terminal, 8 below its surface and at its width (like the dispatch bars): the setup script
/// failed — its output stays in the terminal and the agent starts when the user goes on — or it was not run because
/// `.tr/settings.toml` is broken. The error glyph's shape and the line, never colour alone.
struct SetupStrip: View {
  let session: String
  @Environment(WorkspaceStore.self) private var store

  var body: some View {
    let runs = ScriptRuns.shared
    switch runs.setups[session] {
    case .failed(let code):
      Self.strip(
        glyph: AnyView(StatusGlyph(status: .error, size: 11.5)),
        text: String(ui: "setup 脚本失败（退出码 \(String(code))），输出留在终端里")
      ) {
        Button(Self.goOn(store.session(session)?.kind)) { runs.continueAfterSetup(session) }
      }
    case .skipped(let reason):
      Self.strip(
        glyph: AnyView(Image(systemName: "exclamationmark.circle").font(.system(size: 13, weight: .medium))),
        text: String(ui: "没有运行 setup 脚本：\(reason)")
      ) {
        Button("知道了") { runs.dismissSetupNote(session) }
      }
    default:
      EmptyView()
    }
  }

  /// 仍然启动 <agent>, or 继续打开终端 for a plain terminal.
  static func goOn(_ kind: AgentKind?) -> String {
    guard let agent = kind?.agent else { return String(ui: "继续打开终端") }
    return String(ui: "仍然启动 \(agent.spec.label)")
  }

  /// Figma 144C Setup Strip: 44 high, the glyph (11.5 pt in a 14 pt box) 14 from the leading edge, the button 8 from
  /// the trailing one.
  static func strip(glyph: AnyView, text: String, @ViewBuilder action: () -> some View) -> some View {
    HStack(spacing: 10) {
      glyph.frame(width: 14, height: 14)
      Text(verbatim: text)
        .font(.system(size: 13))
        .lineLimit(1)
        .truncationMode(.tail)
        .help(text)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
      action()
        .controlSize(.small)
    }
    .padding(.leading, 14)
    .padding(.trailing, 8)
    .frame(height: 44)
    .background(Color(nsColor: .quinarySystemFill), in: .rect(cornerRadius: 10))
    .accessibilityElement(children: .contain)
    .padding(.horizontal, 20)
    .padding(.top, -8)
    .padding(.bottom, 16)
  }
}

/// ▶ runs the worktree's `run` script in its own terminal session (or shows it while it runs elsewhere); in the run
/// session itself ■ stops it. Its tooltip: what pressing does · the script's first line · TR_PORT. Only when the shown
/// session's worktree has a `run` script (SessionToolbar asks ScriptRuns).
struct RunScriptButton: View {
  let session: String
  /// Shows a session in the window (the run session).
  let show: (String) -> Void
  @Environment(WorkspaceStore.self) private var store

  var body: some View {
    let runs = ScriptRuns.shared
    let worktree = store.worktree(of: session)
    let info = worktree.flatMap { runs.info($0.path) }
    let runSession = worktree.flatMap { runs.runSession(of: $0.id) }
    let action = ScriptRuns.action(running: runs.isRunning(runSession), runIsShown: runSession == session)
    let title = Self.title(action, command: info?.scripts.run ?? "", port: info?.port)
    Toggle(
      isOn: Binding(
        get: { action != .start },
        set: { _ in
          guard let worktree else { return }
          Task { await runs.press(worktree: worktree, action, show: show) }
        })
    ) {
      Label(Self.label(action), systemImage: action == .stop ? "stop.fill" : "play.fill")
    }
    .toggleStyle(.button)
    .help(title)
    .accessibilityLabel(Text(verbatim: Self.label(action)))
  }

  static func label(_ action: ScriptRuns.RunAction) -> String {
    switch action {
    case .start: String(ui: "运行 run 脚本")
    case .show: String(ui: "显示正在运行的 run")
    case .stop: String(ui: "停止 run 脚本")
    }
  }

  /// SessionHeader.tsx: the label, the script's first line (60 characters at most) and the port.
  static func title(_ action: ScriptRuns.RunAction, command: String, port: Double?) -> String {
    let first = command.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
    let line = first.count > 60 ? String(first.prefix(60)) + "…" : first
    return [label(action), line.isEmpty ? nil : line, port.map { "TR_PORT \(OrderedJSON.number($0).stringify())" }]
      .compactMap { $0 }.joined(separator: " · ")
  }
}
