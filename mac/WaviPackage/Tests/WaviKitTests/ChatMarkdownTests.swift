// ChatMarkdown: the chat's Markdown blocks (GitHub Markdown as the Electron chat's react-markdown draws it) and the
// composer's list continuation and code fences. No TS vectors: the reference is a Markdown library, not a Wavi module.
import Testing

@testable import WaviKit

@Test func markdownBlocksSplitAsGitHubDoes() {
  let text = """
    # Title #
    Some *words*
    go on.

    - a
    - [x] done
      - nested
    1. one
    2) two

    ```Swift extra
      let x = 1
    ```
    > quoted
    > **line**

    | a | b \\| c | d |
    |:--|:-:|--:|
    | 1 | 2 |
    ---
    ~~~
    raw ```
    """
  let blocks = ChatMarkdown.blocks(text)
  #expect(
    blocks == [
      .heading(level: 1, text: "Title"),
      .paragraph("Some *words*\ngo on."),
      .list(
        ordered: false,
        items: [
          ChatMarkdownItem(number: nil, checked: nil, text: "a", depth: 0),
          ChatMarkdownItem(number: nil, checked: true, text: "done", depth: 0),
          ChatMarkdownItem(number: nil, checked: nil, text: "nested", depth: 1),
        ]),
      .list(
        ordered: true,
        items: [
          ChatMarkdownItem(number: 1, checked: nil, text: "one", depth: 0),
          ChatMarkdownItem(number: 2, checked: nil, text: "two", depth: 0),
        ]),
      .code(language: "swift", code: "  let x = 1"),
      .quote([.paragraph("quoted\n**line**")]),
      .table(
        header: ["a", "b | c", "d"], alignments: [.leading, .center, .trailing], rows: [["1", "2", ""]]),
      .rule,
      .code(language: nil, code: "raw ```"),
    ])
}

@Test func markdownEdgeCases() {
  #expect(ChatMarkdown.blocks("") == [])
  #expect(ChatMarkdown.blocks("#nope") == [.paragraph("#nope")])
  #expect(ChatMarkdown.blocks("- - -") == [.rule])
  #expect(ChatMarkdown.blocks("a | b") == [.paragraph("a | b")])
  // A table right under a paragraph's line, as GitHub draws it; a header of another width is no table.
  #expect(
    ChatMarkdown.blocks("**验证**\n| 检查 | 状态 |\n|---|---|\n| vitest | 已验证 |") == [
      .paragraph("**验证**"),
      .table(header: ["检查", "状态"], alignments: [.leading, .leading], rows: [["vitest", "已验证"]]),
    ])
  #expect(ChatMarkdown.blocks("a | b | c\n|---|---|") == [.paragraph("a | b | c\n|---|---|")])
  #expect(ChatMarkdown.blocks("说明\nfoo |\n---") == [.paragraph("说明\nfoo |"), .rule])
  #expect(ChatMarkdown.blocks("```\nunclosed") == [.code(language: nil, code: "unclosed")])
  #expect(
    ChatMarkdown.blocks("- a\n\n- b") == [
      .list(
        ordered: false,
        items: [
          ChatMarkdownItem(number: nil, checked: nil, text: "a", depth: 0),
          ChatMarkdownItem(number: nil, checked: nil, text: "b", depth: 0),
        ])
    ])
  #expect(
    ChatMarkdown.blocks("- a\n  more") == [
      .list(ordered: false, items: [ChatMarkdownItem(number: nil, checked: nil, text: "a\nmore", depth: 0)])
    ])
}

@Test func composerListsGoOn() {
  #expect(ChatMarkdown.continuation(of: "- item") == "- ")
  #expect(ChatMarkdown.continuation(of: "  * item") == "  * ")
  #expect(ChatMarkdown.continuation(of: "9. nine") == "10. ")
  #expect(ChatMarkdown.continuation(of: "3) three") == "4) ")
  #expect(ChatMarkdown.continuation(of: "- [x] done") == "- [ ] ")
  #expect(ChatMarkdown.continuation(of: "- ") == "")
  #expect(ChatMarkdown.continuation(of: "1.") == "")
  #expect(ChatMarkdown.continuation(of: "plain") == nil)
  #expect(ChatMarkdown.continuation(of: "-dash") == nil)
}

@Test func composerKnowsCodeFences() {
  let text = "look\n```ts\nlet a\n```\nafter"
  let units = Array(text.utf16)
  func at(_ needle: String) -> Int {
    let n = Array(needle.utf16)
    for i in 0...(units.count - n.count) where Array(units[i..<i + n.count]) == n { return i + n.count }
    return -1
  }
  #expect(!ChatMarkdown.inCodeFence(text, caret: at("look")))
  #expect(!ChatMarkdown.inCodeFence(text, caret: at("```ts")))
  #expect(ChatMarkdown.inCodeFence(text, caret: at("let a")))
  #expect(!ChatMarkdown.inCodeFence(text, caret: at("after")))
  #expect(ChatMarkdown.inCodeFence("```\n", caret: 4))
  #expect(!ChatMarkdown.inCodeFence("", caret: 0))
}

@Test func alertsAndInsightsAreCallouts() {
  let text = """
    > [!NOTE]
    > Restart the server.

    > [!warning]
    > Old tokens expire.

    > [!NOPE]
    > stays a quote

    `★ Insight ─────────────────────────────────────`
    - one
    - two
    `─────────────────────────────────────────────────`
    after

    ★ Insight ───
    still open
    """
  #expect(
    ChatMarkdown.blocks(text) == [
      .callout(.note, [.paragraph("Restart the server.")]),
      .callout(.warning, [.paragraph("Old tokens expire.")]),
      .quote([.paragraph("[!NOPE]\nstays a quote")]),
      .callout(
        .insight,
        [
          .list(
            ordered: false,
            items: [
              ChatMarkdownItem(number: nil, checked: nil, text: "one", depth: 0),
              ChatMarkdownItem(number: nil, checked: nil, text: "two", depth: 0),
            ])
        ]),
      .paragraph("after"),
      .callout(.insight, [.paragraph("still open")]),
    ])
  #expect(ChatMarkdown.isInsightOpen("★ Insight ─────"))
  #expect(!ChatMarkdown.isInsightOpen("★ Insight"))
  #expect(!ChatMarkdown.isInsightOpen("    ★ Insight ─────"))
  #expect(ChatMarkdown.isInsightClose("`───`"))
  #expect(!ChatMarkdown.isInsightClose("──"))
}

@Test func anInsightRuleInsideItsCodeIsCode() {
  let text = "★ Insight ───\n```\n───\n```\n───\nafter"
  #expect(
    ChatMarkdown.blocks(text) == [
      .callout(.insight, [.code(language: nil, code: "───")]),
      .paragraph("after"),
    ])
}
