// The native Mac app (PRD §6.21): one empty window until the Liquid Glass design (ROADMAP N0) and N3 fill it.
import SwiftUI
import WaviCore

@main
struct WaviMacApp: App {
  var body: some Scene {
    Window("Wavi", id: "main") {
      Color.clear.frame(minWidth: 640, minHeight: 400)
    }
  }
}
