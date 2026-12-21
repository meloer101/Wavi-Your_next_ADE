// 笔记 (PRD v1.371 ③, docs/prd/2026-12-20-design-task-list-notebook.md, Figma 167D / 167E): each project's pages of
// plain markdown, one `<userData>/notes/<projectId>/<pageId>.md` each. What a page's title is, the order pages are
// listed in, what the menu bar panel's ⏎ does to a page's text and what 「转成任务」 makes of a selection; WaviCore's
// NoteStore keeps the files.
import Foundation

/// One page: its file's text and when it last changed (epoch ms).
public struct NotePage: Hashable, Sendable, Identifiable {
  public let id: String
  public let projectId: String
  public var text: String
  public var modified: Double

  public init(id: String, projectId: String, text: String, modified: Double) {
    self.id = id
    self.projectId = projectId
    self.text = text
    self.modified = modified
  }

  /// The first line, without the heading marks in front (`NoteText.title`).
  public var title: String { NoteText.title(text) }
}

public enum NoteText {
  /// The longest a page's text may be (a megabyte of UTF-16); longer text is not saved.
  public static let maxText = 1_000_000

  /// A page's title: its first line, without leading `#` marks and the spaces around it; "" for an empty first line.
  public static func title(_ text: String) -> String {
    let first = text.prefix { $0 != "\n" && $0 != "\r\n" && $0 != "\r" }
    let unmarked = first.drop { $0 == "#" }
    // `#tag` with no space is not a heading in markdown: the title keeps it.
    let heading = unmarked.count < first.count && (unmarked.first.map { $0 == " " || $0 == "\t" } ?? true)
    return String(heading ? unmarked : first).trimmingCharacters(in: .whitespaces)
  }

  /// Last changed first; equal times by id, so the order is the same on every read.
  public static func ordered(_ pages: [NotePage]) -> [NotePage] {
    pages.sorted { a, b in a.modified != b.modified ? a.modified > b.modified : a.id < b.id }
  }

  /// The page list's groups (Figma 167E): one per project in `projects` order that has pages, each ordered; pages of
  /// a project that is not in the workspace any more are not listed (their files stay).
  public static func groups(_ pages: [NotePage], projects: [String]) -> [(projectId: String, pages: [NotePage])] {
    let byProject = Dictionary(grouping: pages, by: \.projectId)
    return projects.compactMap { id in
      guard let pages = byProject[id], !pages.isEmpty else { return nil }
      return (id, ordered(pages))
    }
  }

  /// The menu bar panel's ⏎ (Figma 167D 「Panel · 笔记」): `addition` on a line of its own after the page's text, its
  /// trailing blank lines and spaces dropped; the text unchanged when there is nothing to add.
  public static func appending(_ addition: String, to text: String) -> String {
    let added = addition.trimmingTrailingWhitespace
    guard !added.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
    if text.isEmpty { return added + "\n" }
    return text + (text.hasSuffix("\n") ? "" : "\n") + added + "\n"
  }

  /// 「转成任务」: the selection as a card's title (its first line, ≤ 120, without a list, heading or checkbox mark in
  /// front) and body (the rest, ≤ 8 000); nil when nothing but marks and spaces is selected.
  public static func task(fromSelection selection: String) -> (title: String, body: String)? {
    let lines = selection.split(separator: "\n", omittingEmptySubsequences: false)
    guard let firstIndex = lines.firstIndex(where: { !unmarked(String($0)).isEmpty }) else { return nil }
    var rest = [unmarked(String(lines[firstIndex]))]
    rest += lines[(firstIndex + 1)...].map(String.init)
    guard let split = TaskCardText.split(rest.joined(separator: "\n")) else { return nil }
    return (split.title, split.body.jsSlice(0, TaskLimits.body))
  }

  /// A line without the markdown marks in front of it: `#`…, `-` / `*` / `+`, `1.`, `[ ]` / `[x]`, `>`.
  static func unmarked(_ line: String) -> String {
    var rest = Substring(line.trimmingCharacters(in: .whitespaces))
    func dropMark(_ mark: (Substring) -> Substring.Index?) -> Bool {
      guard let end = mark(rest) else { return false }
      let after = rest[end...]
      guard after.isEmpty || after.first == " " || after.first == "\t" else { return false }
      rest = after.drop { $0 == " " || $0 == "\t" }
      return true
    }
    _ = dropMark { s in s.first == "#" ? s.firstIndex { $0 != "#" } ?? s.endIndex : nil }
    _ = dropMark { s in s.first == ">" ? s.index(after: s.startIndex) : nil }
    _ = dropMark { s in
      if let c = s.first, "-*+".contains(c) { return s.index(after: s.startIndex) }
      let digits = s.prefix { $0.isASCII && $0.isNumber }
      guard !digits.isEmpty, digits.count <= 9, s.dropFirst(digits.count).first.map({ $0 == "." || $0 == ")" }) == true
      else { return nil }
      return s.index(s.startIndex, offsetBy: digits.count + 1)
    }
    _ = dropMark { s in
      ["[ ]", "[x]", "[X]"].contains(where: { s.hasPrefix($0) }) ? s.index(s.startIndex, offsetBy: 3) : nil
    }
    return String(rest).trimmingCharacters(in: .whitespaces)
  }

  /// A name a page or project folder may have on disk: 1–128 characters, no `/`, NUL or leading `.`.
  public static func isSafeName(_ name: String) -> Bool {
    !name.isEmpty && name.utf16.count <= 128 && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\0")
  }

  /// How long ago a page changed, as the page list and the panel write it (Figma 167E: 刚刚, 昨天, 12月16日).
  public enum Age: Equatable, Sendable {
    case justNow
    case minutes(Int)
    case hours(Int)
    case yesterday
    /// Earlier: the day it changed.
    case day(Date)
  }

  /// Under a minute: just now; under an hour: minutes; the same day: hours; the day before: yesterday; else the date.
  public static func age(modified: Double, now: Double, calendar: Calendar = .current) -> Age {
    let seconds = max(0, (now - modified) / 1000)
    if seconds < 60 { return .justNow }
    if seconds < 3600 { return .minutes(Int(seconds / 60)) }
    let then = Date(timeIntervalSince1970: modified / 1000)
    let today = Date(timeIntervalSince1970: now / 1000)
    if calendar.isDate(then, inSameDayAs: today) { return .hours(Int(seconds / 3600)) }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
      calendar.isDate(then, inSameDayAs: yesterday)
    {
      return .yesterday
    }
    return .day(then)
  }
}

extension String {
  fileprivate var trimmingTrailingWhitespace: String {
    var s = Substring(self)
    while let last = s.last, last.isWhitespace { s.removeLast() }
    return String(s)
  }
}
