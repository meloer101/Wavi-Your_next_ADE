// Settings (Figma 138N). Placeholder until the settings unit fills it.
import SwiftUI

struct SettingsSheet: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    Text("设置")
      .padding(40)
      .onExitCommand { dismiss() }
  }
}
