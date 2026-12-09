// The ⌘K command palette (Figma 138E). Placeholder until the palette unit fills it.
import SwiftUI

struct CommandPalette: View {
  let state: ShellState
  @Binding var selection: SidebarSelection?
  @Binding var selectedTab: String
  @Binding var inspector: InspectorView?
  @Environment(Overlays.self) private var overlays

  var body: some View {
    Text(verbatim: "⌘K")
      .padding(20)
      .glassEffect(.regular, in: .rect(cornerRadius: 20))
      .onExitCommand { overlays.palette = false }
  }
}
