// The two marks every session carries (Figma 「macos设计体系」 · Status Glyph, Agent Mark).
import SwiftUI

/// A session's status: its own SF Symbol shape plus the status colour. Running turns only where `turns` is set (the
/// selected sidebar row and the active tab): six turning glyphs kept a Release build at about 35 % CPU while idle.
struct StatusGlyph: View {
  let status: SessionStatus
  var size: CGFloat = 13
  var turns = false

  var body: some View {
    Image(systemName: status.symbol)
      .font(.system(size: size, weight: .medium))
      .foregroundStyle(status.tint)
      .symbolEffect(.rotate, isActive: turns && status == .running)
      .frame(width: 16, height: 16)
      .accessibilityLabel(Text(status.title))
  }
}

/// The agent's monochrome logo, coloured like the text; the shell uses an SF Symbol.
struct AgentMark: View {
  let agent: AgentMarkKind
  var size: CGFloat = 16

  var body: some View {
    Group {
      switch agent {
      case .claude: Image("Agents/claude").resizable()
      case .codex: Image("Agents/codex").resizable()
      case .gemini: Image("Agents/gemini").resizable()
      case .shell: Image(systemName: "apple.terminal").font(.system(size: size * 0.8125)).imageScale(.small)
      }
    }
    .foregroundStyle(.primary)
    .frame(width: size, height: size)
  }
}
