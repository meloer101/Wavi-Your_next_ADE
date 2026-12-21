// 笔记 (PRD v1.371 ③, Figma 167D / 167E): a page's title, the pages' order and groups, the panel's append, what
// 「转成任务」 makes of a selection, and the pages' ages.
import Foundation
import Testing

@testable import WaviKit

private func page(_ id: String, _ project: String = "p1", _ text: String = "", at modified: Double) -> NotePage {
  NotePage(id: id, projectId: project, text: text, modified: modified)
}

@Suite struct NoteTitleTests {
  @Test(arguments: [
    ("导出配置的想法\n设置页可以一键导出", "导出配置的想法"),
    ("# 导出配置的想法\n正文", "导出配置的想法"),
    ("###   标题  \n", "标题"),
    ("  空格在前\n", "空格在前"),
    ("#tag 不是标题", "#tag 不是标题"),
    ("#\n正文", ""),
    ("\n第二行", ""),
    ("", ""),
    ("只有一行", "只有一行"),
    ("Windows 行尾\r\n下一行", "Windows 行尾"),
  ])
  func titleIsTheFirstLineWithoutHeadingMarks(text: String, title: String) {
    #expect(NoteText.title(text) == title)
    #expect(page("a", "p1", text, at: 0).title == title)
  }
}

@Suite struct NoteOrderTests {
  @Test func lastChangedFirstThenById() {
    let pages = [page("b", at: 10), page("a", at: 10), page("c", at: 30), page("d", at: 5)]
    #expect(NoteText.ordered(pages).map(\.id) == ["c", "a", "b", "d"])
  }

  @Test func groupsFollowTheProjectsOrderAndSkipUnknownOrEmpty() {
    let pages = [page("a", "p2", at: 1), page("b", "p1", at: 2), page("c", "gone", at: 3), page("d", "p2", at: 4)]
    let groups = NoteText.groups(pages, projects: ["p1", "p2", "p3"])
    #expect(groups.map(\.projectId) == ["p1", "p2"])
    #expect(groups.map { $0.pages.map(\.id) } == [["b"], ["d", "a"]])
  }
}

@Suite struct NoteAppendTests {
  @Test(arguments: [
    ("", "先记着", "先记着\n"),
    ("标题\n正文", "先记着", "标题\n正文\n先记着\n"),
    ("标题\n正文\n", "先记着\n周末想\n\n", "标题\n正文\n先记着\n周末想\n"),
    ("标题\n", "  \n ", "标题\n"),
    ("标题", "", "标题"),
  ])
  func appendsOnALineOfItsOwn(text: String, addition: String, result: String) {
    #expect(NoteText.appending(addition, to: text) == result)
  }
}

@Suite struct NoteToTaskTests {
  @Test func firstLineIsTheTitleTheRestTheBody() throws {
    let split = try #require(NoteText.task(fromSelection: "导入时如果项目路径不存在\n标灰而不是报错\n再想想"))
    #expect(split.title == "导入时如果项目路径不存在")
    #expect(split.body == "标灰而不是报错\n再想想")
  }

  @Test(arguments: [
    ("- 导入时如果项目路径不存在，标灰而不是报错", "导入时如果项目路径不存在，标灰而不是报错"),
    ("* 星号列表", "星号列表"),
    ("12. 有序列表", "有序列表"),
    ("- [ ] 没勾的", "没勾的"),
    ("- [x] 勾了的", "勾了的"),
    ("## 还没想清楚", "还没想清楚"),
    ("> 引用", "引用"),
    ("-不是列表", "-不是列表"),
    ("2026.12 不是有序列表", "2026.12 不是有序列表"),
  ])
  func listHeadingAndCheckboxMarksAreDroppedFromTheTitle(selection: String, title: String) throws {
    #expect(try #require(NoteText.task(fromSelection: selection)).title == title)
  }

  @Test func leadingBlankAndMarkOnlyLinesAreSkipped() throws {
    let split = try #require(NoteText.task(fromSelection: "\n- \n  - 真正的标题\n- 第二条"))
    #expect(split.title == "真正的标题")
    #expect(split.body == "- 第二条")
  }

  @Test(arguments: ["", "  \n\n", "- ", "#", "- [ ]"])
  func nothingButMarksMakesNoTask(selection: String) {
    #expect(NoteText.task(fromSelection: selection) == nil)
  }

  @Test func aLongFirstLineIsCutAt120AndTheRestStartsTheBody() throws {
    let long = String(repeating: "字", count: 130)
    let split = try #require(NoteText.task(fromSelection: long + "\n下一行"))
    #expect(split.title.utf16.count == TaskLimits.title)
    #expect(split.body == String(repeating: "字", count: 10) + "\n下一行")
  }

  @Test func theBodyIsCutAtTheCardLimit() throws {
    let split = try #require(NoteText.task(fromSelection: "标题\n" + String(repeating: "a", count: 9_000)))
    #expect(split.body.utf16.count == TaskLimits.body)
  }
}

@Suite struct NoteNameAndAgeTests {
  @Test(arguments: [
    ("p1", true), ("3f2a-uuid", true), ("", false), (".hidden", false), ("..", false), ("a/b", false),
    ("a\0b", false), (String(repeating: "x", count: 129), false),
  ])
  func safeNames(name: String, safe: Bool) {
    #expect(NoteText.isSafeName(name) == safe)
  }

  @Test func ages() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
    // 2026-12-20 10:40 in Shanghai.
    let now: Double = 1_797_734_400 * 1000
    func age(_ secondsAgo: Double) -> NoteText.Age {
      NoteText.age(modified: now - secondsAgo * 1000, now: now, calendar: calendar)
    }
    #expect(age(0) == .justNow)
    #expect(age(59) == .justNow)
    #expect(age(-5) == .justNow)
    #expect(age(60) == .minutes(1))
    #expect(age(3599) == .minutes(59))
    #expect(age(2 * 3600) == .hours(2))
    #expect(age(12 * 3600) == .yesterday)
    let older = now - 4 * 86_400 * 1000
    #expect(age(4 * 86_400) == .day(Date(timeIntervalSince1970: older / 1000)))
  }
}
