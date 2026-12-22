// 设置 · App 图标 (PRD v1.386): every choice has its picture in the catalog and, but for the app's own, is declared as an
// alternate icon, so iOS can take it.
import Testing
import UIKit
@testable import Wavi

@Suite struct AppIconTests {
  @Test func everyChoiceHasAThumbnail() {
    for choice in AppIconChoice.allCases {
      #expect(UIImage(named: choice.thumbnail) != nil, "\(choice.thumbnail)")
    }
  }

  @Test func everyOtherIconIsDeclaredAsAnAlternate() throws {
    let icons = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any])
    let alternates = try #require(icons["CFBundleAlternateIcons"] as? [String: Any])
    #expect(AppIconChoice.allCases.compactMap(\.alternateName).sorted() == alternates.keys.sorted())
  }

  @Test func theSystemsNameMapsBackToAChoice() {
    for choice in AppIconChoice.allCases { #expect(AppIconChoice.named(choice.alternateName) == choice) }
    #expect(AppIconChoice.named(nil) == .sunset)
    #expect(AppIconChoice.named("AppIconTeal") == .sunset)
  }
}
