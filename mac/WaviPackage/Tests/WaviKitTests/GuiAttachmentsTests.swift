// GuiAttachments: the attachment helpers of src/main/gui/launch.ts (cases from launch.test.ts).
import Testing

@testable import WaviKit

@Suite struct GuiAttachmentsTests {
  @Test func imagePaths() {
    #expect(GuiAttachments.isImagePath("/a/b.PNG"))
    #expect(GuiAttachments.isImagePath("x.jpeg"))
    #expect(GuiAttachments.isImagePath("x.webp"))
    #expect(!GuiAttachments.isImagePath("x.pdf"))
    #expect(!GuiAttachments.isImagePath("png"))
  }

  @Test func withPaths() {
    #expect(GuiAttachments.withPaths("hi", []) == "hi")
    #expect(GuiAttachments.withPaths("hi", ["/a", "/b"]) == "hi\n\n/a\n/b")
    #expect(GuiAttachments.withPaths("  ", ["/a"]) == "/a")
  }

  @MainActor @Test func split() async {
    let none = await GuiAttachments.split(["/a.png", "/b.txt"], image: nil)
    #expect(none.images.isEmpty && none.paths == ["/a.png", "/b.txt"])

    let block = InlineImage(mediaType: "image/png", data: "AAAA")
    let some = await GuiAttachments.split(["/a.png", "/b.txt", "/c.gif"]) { path in
      path == "/c.gif" ? nil : block
    }
    #expect(some.images == [block])
    #expect(some.paths == ["/b.txt", "/c.gif"])

    // Past the inline cap the rest go as paths.
    let big = InlineImage(mediaType: "image/png", data: String(repeating: "A", count: 30_000_000))
    let capped = await GuiAttachments.split(["/a.png", "/b.png"]) { _ in big }
    #expect(capped.images.isEmpty && capped.paths == ["/a.png", "/b.png"])
  }

  @Test func systemPromptArgs() {
    #expect(GuiAttachments.takesSystemPromptArgs(.claudeStream))
    #expect(!GuiAttachments.takesSystemPromptArgs(.acp))
  }
}
