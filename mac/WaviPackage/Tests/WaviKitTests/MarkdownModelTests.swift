// Replays Vectors/markdown-model.json (src/renderer/panels/files/markdown-model.vectors.test.ts).
import Testing

@testable import WaviKit

@Suite struct MarkdownModelTests {
  static let file = "markdown-model"
  static let paths = VectorCase.list(file, "isMarkdownPath") { v, _ in v["path"]?.string ?? "" }
  static let hrefs = VectorCase.list(file, "resolveMarkdownHref") { v, _ in
    "'\(v["href"]?.string ?? "")' from \(v["from"]?.string ?? "")"
  }
  static let images = VectorCase.list(file, "imagePath") { v, _ in
    "'\(v["src"]?.string ?? "")' from \(v["from"]?.string ?? "")"
  }
  static let slugs = VectorCase.list(file, "headingSlug") { v, _ in "'\(v["text"]?.string ?? "")'" }

  @Test(arguments: paths) func isMarkdownPath(_ c: VectorCase) {
    #expect(MarkdownModel.isMarkdownPath(c.value["path"]!.string!) == (c.value["out"] == .bool(true)))
  }

  @Test(arguments: hrefs) func resolveHref(_ c: VectorCase) {
    let out = MarkdownModel.resolveHref(c.value["href"]!.string!, from: c.value["from"]!.string!)
    let expected: MarkdownHref? =
      switch c.value["out"]?["kind"]?.string {
      case "url": .url(c.value["out"]!["url"]!.string!)
      case "anchor": .anchor(c.value["out"]!["id"]!.string!)
      case "file": .file(path: c.value["out"]!["path"]!.string!, line: c.value["out"]!["line"]?.number.map { Int($0) })
      default: nil
      }
    #expect(out == expected)
  }

  @Test(arguments: images) func imagePath(_ c: VectorCase) {
    #expect(MarkdownModel.imagePath(c.value["src"]!.string!, from: c.value["from"]!.string!) == c.value["out"]?.string)
  }

  @Test(arguments: slugs) func headingSlug(_ c: VectorCase) {
    #expect(MarkdownModel.headingSlug(c.value["text"]!.string!) == c.value["out"]!.string!)
  }
}
