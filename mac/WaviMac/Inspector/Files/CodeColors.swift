// The colours of highlighted code (Figma 90C; src/renderer/gui/Chat.module.css `.hl`): WaviKit's Highlight.role picks a
// role per scope, and each role takes the terminal's colour for it (TerminalSurface's ANSI palette: violet = purple,
// yellow = orange), which follows light and dark by itself. Every view that colours code draws through `attributed`.
import SwiftUI
import WaviKit

extension HighlightRole {
  var color: Color {
    switch self {
    case .keyword: Color(nsColor: .systemPurple)
    case .string: Color(nsColor: .systemGreen)
    case .number: Color(nsColor: .systemOrange)
    case .title: Color(nsColor: .systemBlue)
    case .type: Color(nsColor: .systemCyan)
    case .comment: Color(nsColor: .secondaryLabelColor)
    case .deletion: Color(nsColor: .systemRed)
    }
  }
}

enum CodeColors {
  /// A line's tokens as one text run per token; a plain token keeps the text's colour.
  static func attributed(_ tokens: [HighlightToken]) -> AttributedString {
    var out = AttributedString()
    for token in tokens {
      var run = AttributedString(token.text)
      if let role = Highlight.role(token.kind) { run.foregroundColor = role.color }
      out += run
    }
    return out
  }
}
