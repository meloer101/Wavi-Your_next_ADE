// The new-session sheet (Figma 138F). Placeholder until the new-session unit fills it.
import SwiftUI

struct NewSessionSheet: View {
  let state: ShellState
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    Text("新建会话")
      .padding(40)
      .onExitCommand { dismiss() }
  }
}
