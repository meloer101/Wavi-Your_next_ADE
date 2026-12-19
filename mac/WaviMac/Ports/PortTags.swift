// `:5173` tags for a session (PRD F14; src/renderer/panels/browser/PortTags.tsx): the first two of its listening ports,
// then +N with the rest in the tooltip. A click opens the page in the browser; the context menu ends the process.
// Nothing is drawn when the session listens on nothing.
import SwiftUI
import WaviKit

struct PortTags: View {
  let sessionId: String
  var max = 2
  @Environment(SessionPorts.self) private var ports

  var body: some View {
    let list = ports.ports(sessionId)
    if !list.isEmpty {
      HStack(spacing: 4) {
        ForEach(list.prefix(max), id: \.self) { port in
          PortTag(port: port) {
            ports.open(port)
          } end: {
            Task { await ports.end(sessionId, port) }
          }
        }
        if list.count > max {
          Text(verbatim: "+\(list.count - max)")
            .help(Text(verbatim: list.dropFirst(max).map { ":\($0.port)" }.joined(separator: " ")))
        }
      }
      .font(.system(size: 11, design: .monospaced))
      .foregroundStyle(.tertiary)
      .fixedSize()
    }
  }
}

private struct PortTag: View {
  let port: ListeningPort
  let open: () -> Void
  let end: () -> Void
  @State private var hovered = false

  var body: some View {
    let url = ListeningPorts.url(port)
    Button(action: open) {
      Text(verbatim: ":\(port.port)")
        .foregroundStyle(hovered ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
        .padding(.horizontal, 4)
        .frame(height: 16)
        .background(.primary.opacity(hovered ? 0.08 : 0), in: .rect(cornerRadius: 4))
        .contentShape(.rect)
    }
    .buttonStyle(.plain)  // plain: the tag draws its own hover; it is 16 high, too small for a pane
    .onHover { hovered = $0 }
    .help(Text(verbatim: (port.label.isEmpty ? "" : "\(port.label) · ") + url))
    .accessibilityLabel(Text("打开 \(url)"))
    .contextMenu {
      Button("结束进程…", role: .destructive, action: end)
    }
  }
}
