// 设置 · 外观's App 图标 (Figma 171A `2768:65020`, PRD v1.386): four colour schemes of the W wave, drawn by
// scripts/app-icon/render.py. The bundle's icon is 落日; another one is drawn in the Dock only while Wavi runs, since
// writing into the bundle would break its signature.
import AppKit
import SwiftUI

enum AppIconStyle: String, CaseIterable, Identifiable {
  case sunset, aurora, lagoon, neon

  static let key = "appearance.appIcon"

  static func stored(_ defaults: UserDefaults = .standard) -> AppIconStyle {
    defaults.string(forKey: key).flatMap(AppIconStyle.init(rawValue:)) ?? .sunset
  }

  var id: String { rawValue }

  var image: NSImage? { NSImage(named: "AppIcon" + rawValue.capitalized) }

  var name: String {
    switch self {
    case .sunset: String(ui: "落日")
    case .aurora: String(ui: "极光")
    case .lagoon: String(ui: "晴海")
    case .neon: String(ui: "霓虹")
    }
  }

  /// Puts this icon in the Dock; nil gives the Dock back the bundle's own.
  @MainActor
  func apply() {
    NSApplication.shared.applicationIconImage = self == .sunset ? nil : image
  }
}

/// The four icons in a row, the chosen one on a filled tile.
struct AppIconPicker: View {
  @Binding var choice: AppIconStyle

  var body: some View {
    HStack(spacing: 12) {
      ForEach(AppIconStyle.allCases) { style in
        Button {
          choice = style
        } label: {
          VStack(spacing: 6) {
            if let image = style.image {
              Image(nsImage: image).resizable().frame(width: 64, height: 64)
            }
            Text(style.name).font(.system(size: 12))
          }
          .frame(width: 84)
          .padding(.vertical, 8)
          .background(Color.primary.opacity(style == choice ? 0.11 : 0), in: .rect(cornerRadius: 8))
        }
        .buttonStyle(.stateRow(radius: 8))
        .accessibilityIdentifier("appearance.appIcon.\(style.rawValue)")
        .accessibilityAddTraits(style == choice ? .isSelected : [])
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 4)
  }
}
