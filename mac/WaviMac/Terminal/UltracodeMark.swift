// The terminal session header's Ultracode mark (PRD F25, Figma 147N, SessionHeader.tsx `UltracodeBadge`): Ultracode is
// on in a Claude terminal when the user turned it on there (/effort ultracode); Wavi never does. Each Claude terminal on
// screen reads its viewport every 1.5 s for the tag on its prompt box border (StartupScreen.ultracodeOnScreen); a
// screen with no prompt box keeps the last answer. The mark goes when Claude goes: its process exits (or fails to
// start), the launch script reports it exited back to the shell, or the session closes; Claude's last screen, which
// stays above the shell prompt, is not read again until a new process starts in the session.
import SwiftUI
import WaviKit

@MainActor @Observable
final class UltracodeMarks {
  static let shared = UltracodeMarks()

  /// The terminal sessions whose screen last showed ultracode on.
  private(set) var on: Set<String> = []
  /// Sessions whose agent has ended: their screen is not read until a new process starts.
  @ObservationIgnored private var ended: Set<String> = []

  /// How often a shown Claude terminal's screen is read (SessionHeader.tsx `ULTRACODE_READ_MS`).
  static let interval: Duration = .milliseconds(1500)

  /// Reads `session`'s screen now and every `interval` until the task is cancelled (its pane left the screen).
  func follow(_ session: String) async {
    while !Task.isCancelled {
      read(session)
      try? await Task.sleep(for: Self.interval)
    }
  }

  /// One reading of `session`'s screen; nothing changes when it has no prompt box (or no view), or its agent ended.
  func read(_ session: String) {
    guard !ended.contains(session), let screen = terminalScreen(session),
      let seen = StartupScreen.ultracodeOnScreen(screen)
    else { return }
    if seen { on.insert(session) } else { on.remove(session) }
  }

  /// The session's agent ended (its process exited or failed to start, or the launch script's exit marker).
  func agentEnded(_ session: String) {
    ended.insert(session)
    on.remove(session)
  }

  /// A new process starts in the session.
  func started(_ session: String) {
    ended.remove(session)
    on.remove(session)
  }

  /// The session closed.
  func closed(_ session: String) {
    ended.remove(session)
    on.remove(session)
  }
}

/// Figma 147N: the umbrella and `Ultracode` in a faint capsule, without the glass of the toolbar's buttons. Sampled
/// against the frame's pixels: 12 pt regular, ink 85 % of the label colour (37 on the light fill, 224 on the dark).
struct UltracodeBadge: View {
  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "umbrella.fill")
      Text(verbatim: "Ultracode")
    }
    .font(.system(size: 12))
    .foregroundStyle(Color.primary.opacity(0.93))
    .padding(.horizontal, 10)
    .frame(height: 36)
    .background(Color.primary.opacity(0.02), in: .capsule)
    .help(Text("Ultracode 开着：每个任务都编排多个 agent 并行做"))
    .accessibilityElement(children: .combine)
  }
}
