// 设置 · App 图标 (PRD v1.386, Figma F1′ and F14 `2768:69823`): four colour schemes of the W wave, drawn by
// scripts/app-icon/render.py. iOS keeps the choice (also while the app is closed) and tells the user it changed.
import SwiftUI
import UIKit

enum AppIconChoice: String, CaseIterable, Identifiable {
  case sunset, aurora, lagoon, neon

  /// The choice behind `UIApplication.alternateIconName`; nil, or a name this version does not carry, is 落日.
  static func named(_ alternate: String?) -> AppIconChoice { allCases.first { $0.alternateName == alternate } ?? .sunset }

  var id: String { rawValue }

  /// The alternate icon set's name in the catalog; nil is the app's own icon.
  var alternateName: String? { self == .sunset ? nil : "AppIcon" + rawValue.capitalized }

  /// The picture the app can draw: an icon set cannot be loaded as an image.
  var thumbnail: String { "AppIconThumb" + rawValue.capitalized }

  var label: String {
    switch self {
    case .sunset: String(localized: "落日")
    case .aurora: String(localized: "极光")
    case .lagoon: String(localized: "晴海")
    case .neon: String(localized: "霓虹")
    }
  }
}

/// An icon's picture at `side` points, with the corners iOS gives an app icon.
struct AppIconThumb: View {
  let choice: AppIconChoice
  let side: CGFloat

  var body: some View {
    Image(choice.thumbnail).resizable().frame(width: side, height: side)
      .clipShape(RoundedRectangle(cornerRadius: side * 0.23, style: .continuous))
      .accessibilityHidden(true)
  }
}

struct AppIconSettingsView: View {
  @Binding var choice: AppIconChoice
  @State private var failed = false

  var body: some View {
    Form {
      ForEach(AppIconChoice.allCases) { icon in
        Button { take(icon) } label: {
          HStack(spacing: 14) {
            AppIconThumb(choice: icon, side: 56)
            Text(icon.label).font(.ui(.body)).foregroundStyle(Color.textPrimary)
            Spacer()
            if icon == choice { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
          }
        }
        .accessibilityAddTraits(icon == choice ? .isSelected : [])
      }
    }
    .navigationTitle("App 图标")
    .navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.hidden, for: .tabBar)
    .alert("图标没有换成", isPresented: $failed) { Button("好", role: .cancel) {} }
  }

  private func take(_ icon: AppIconChoice) {
    guard icon != choice else { return }
    Task {
      do {
        try await UIApplication.shared.setAlternateIconName(icon.alternateName)
        choice = icon
      } catch {
        failed = true
      }
    }
  }
}
