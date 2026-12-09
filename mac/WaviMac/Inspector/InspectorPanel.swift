// The right panel (Figma 138H, frame only): a floating Liquid Glass panel, 320 wide and resizable from its leading edge,
// with a segmented control over its six views. The views themselves (Git graph, files, browser, Worktree, terminal,
// simulator) are later units.
import AppKit
import SwiftUI

struct InspectorPanel: View {
  @Binding var view: InspectorView?
  @Binding var width: CGFloat

  /// The panel's width limits; 320 is where it opens.
  static let widths: ClosedRange<CGFloat> = 280...560

  @State private var dragStart: CGFloat?

  var body: some View {
    GlassEffectContainer {
      VStack(spacing: 12) {
        InspectorViewPicker(selection: $view)
        Spacer(minLength: 0)
      }
      .padding(12)
      .frame(width: width)
      .frame(maxHeight: .infinity)
      .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
    .overlay(alignment: .leading) { resizeHandle }
  }

  /// A strip on the leading edge that drags the panel wider or narrower.
  private var resizeHandle: some View {
    Color.clear
      .frame(width: 8)
      .contentShape(.rect)
      .offset(x: -4)
      .pointerStyle(.frameResize(position: .leading))
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
          .onChanged { drag in
            let start = dragStart ?? width
            dragStart = start
            width = min(max(start - drag.translation.width, Self.widths.lowerBound), Self.widths.upperBound)
          }
          .onEnded { _ in dragStart = nil })
  }
}

/// The six views as one segmented control across the panel's width. SwiftUI's segmented Picker keeps its intrinsic
/// width on macOS, so this is AppKit's control with equal segments.
private struct InspectorViewPicker: NSViewRepresentable {
  @Binding var selection: InspectorView?

  func makeNSView(context: Context) -> NSSegmentedControl {
    let views = InspectorView.allCases
    let control = NSSegmentedControl(
      images: views.map {
        NSImage(systemSymbolName: $0.symbol, accessibilityDescription: String(localized: $0.title)) ?? NSImage()
      },
      trackingMode: .selectOne,
      target: context.coordinator,
      action: #selector(Coordinator.changed(_:)))
    control.segmentDistribution = .fillEqually
    for (index, view) in views.enumerated() {
      control.setToolTip(String(localized: view.title), forSegment: index)
    }
    control.setContentHuggingPriority(.defaultLow, for: .horizontal)
    return control
  }

  func updateNSView(_ control: NSSegmentedControl, context: Context) {
    context.coordinator.selection = $selection
    control.selectedSegment = selection.flatMap { InspectorView.allCases.firstIndex(of: $0) } ?? -1
  }

  func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

  @MainActor final class Coordinator: NSObject {
    var selection: Binding<InspectorView?>

    init(selection: Binding<InspectorView?>) { self.selection = selection }

    @objc func changed(_ control: NSSegmentedControl) {
      selection.wrappedValue = InspectorView.allCases[control.selectedSegment]
    }
  }
}
