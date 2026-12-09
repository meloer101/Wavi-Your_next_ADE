// The right panel slot (Figma 138H, frame only): the system inspector, 320 wide, with a segmented control over its
// six views. The views themselves (Git graph, files, browser, Worktree, terminal, simulator) are later units.
import SwiftUI

struct InspectorPanel: View {
  @Binding var view: InspectorView?

  var body: some View {
    VStack(spacing: 12) {
      Picker(selection: $view) {
        ForEach(InspectorView.allCases) { view in
          Image(systemName: view.symbol)
            .help(Text(view.title))
            .tag(Optional(view))
        }
      } label: {
        EmptyView()
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .frame(maxWidth: .infinity)
      Spacer(minLength: 0)
    }
    .padding(12)
    .inspectorColumnWidth(min: 320, ideal: 320, max: 320)
  }
}
