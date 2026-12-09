import Testing

@testable import WaviKit

private struct SettingsVectors: Decodable, Sendable {
  struct Sanitize: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let input: String
    let backup: Bool
    let out: String
    var testDescription: String { name }
  }
  struct Patch: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let current: String
    let patch: String
    let out: String
    let changed: Bool
    var testDescription: String { name }
  }
  let defaults: String
  let sanitize: [Sanitize]
  let patch: [Patch]
}

private let vectors = Vectors.load("settings", as: SettingsVectors.self)

@Test func defaults() {
  #expect(AppSettings.defaults.fileText == vectors.defaults)
  #expect(AppSettings.sanitize(nil) == AppSettings.defaults)
}

@Test(arguments: vectors.sanitize)
private func sanitize(_ vector: SettingsVectors.Sanitize) {
  // What loading does: a JSON object is sanitized, anything else is moved aside and replaced by the defaults.
  let raw = OrderedJSON.parse(vector.input)
  let valid = raw?.object != nil
  #expect(!valid == vector.backup)
  #expect(AppSettings.sanitize(valid ? raw : nil).fileText == vector.out)
}

@Test(arguments: vectors.patch)
private func patch(_ vector: SettingsVectors.Patch) throws {
  let stored: OrderedJSON = try #require(OrderedJSON.parse(vector.current))
  let patch: OrderedJSON = try #require(OrderedJSON.parse(vector.patch))
  let current = AppSettings.sanitize(stored)
  #expect(current.fileText == vector.current)
  let next = current.applying(patch)
  #expect(next.fileText == vector.out)
  #expect((next != current) == vector.changed)
}
