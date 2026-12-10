// Replays Vectors/user-name.json (src/main/user-name.vectors.test.ts): what of `id -F` the welcome greeting shows.
import Testing

@testable import WaviKit

@Test func cleanFullNameMatchesTheTS() {
  for item in OrderedVectors.load("user-name").array ?? [] {
    let output = item.object?["output"]?.string ?? ""
    #expect(UserName.cleanFullName(output).jsEquals(item.object?["out"]?.string ?? "-"), "\(output)")
  }
}
