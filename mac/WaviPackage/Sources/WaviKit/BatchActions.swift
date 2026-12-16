// 看板批量操作's 发送消息… (PRD F9 v1.59 / v1.175), the port of src/shared/batch-actions.ts's send half: which picked
// sessions a message reaches and why the others are skipped, the button's label, the recipients line and the
// confirmation that quotes the message and names every recipient (PRD §2: nothing is sent before it), and the result
// line. Replayed by Tests/WaviKitTests/BatchActionsTests.swift against Vectors/batch-actions.json
// (src/shared/batch-actions.vectors.test.ts).
import Foundation

public enum BatchActions {
  public struct Candidate: Hashable, Sendable {
    public var id: String
    public var kind: AgentKind
    public var title: String
    public var status: SessionStatus
    public var phase: AgentPhase?

    public init(id: String, kind: AgentKind, title: String, status: SessionStatus, phase: AgentPhase? = nil) {
      self.id = id
      self.kind = kind
      self.title = title
      self.status = status
      self.phase = phase
    }
  }

  public struct Skip: Hashable, Sendable {
    public var candidate: Candidate
    public var reason: String
  }

  public struct Plan: Hashable, Sendable {
    public var targets: [Candidate] = []
    public var skipped: [Skip] = []
  }

  public struct Failure: Hashable, Sendable {
    public var title: String
    public var message: String

    public init(title: String, message: String) {
      self.title = title
      self.message = message
    }
  }

  /// The longest message the box takes (`MAX_BROADCAST_TEXT`, in UTF-16 units like `text.length`).
  public static let maxText = 20_000
  /// The native confirmation's limit per field (main/confirm-spec.ts), with room to spare.
  static let maxDialogText = 480
  static let previewChars = 160

  /// `batchPlan('send', …)`: any CLI agent takes a message; a plain terminal and an exited session do not.
  public static func sendPlan(_ candidates: [Candidate], lang: Lang) -> Plan {
    var plan = Plan()
    for candidate in candidates {
      if candidate.kind == .shell {
        plan.skipped.append(Skip(candidate: candidate, reason: localized("终端不是 agent", lang)))
      } else if candidate.status == .exited || candidate.phase == .exited {
        plan.skipped.append(Skip(candidate: candidate, reason: localized("已退出", lang)))
      } else {
        plan.targets.append(candidate)
      }
    }
    return plan
  }

  /// `batchButtonLabel('send', n)`: what the button does and to how many (0 = disabled).
  public static func sendLabel(_ count: Int, lang: Lang) -> String {
    count > 0 ? localized("发送给 \(count) 个…", lang) : localized("发送给 0 个", lang)
  }

  private static func list(_ items: [String], lang: Lang) -> String {
    items.joined(separator: lang == .zh ? "、" : ", ")
  }

  /// `skippedText`: one part per reason, `跳过 2 个：终端不是 agent（终端）；已退出（修复登录）`; nil when none.
  public static func skippedText(_ plan: Plan, lang: Lang) -> String? {
    guard !plan.skipped.isEmpty else { return nil }
    var reasons: [String] = []
    var titles: [String: [String]] = [:]
    for skip in plan.skipped {
      if titles[skip.reason] == nil { reasons.append(skip.reason) }
      titles[skip.reason, default: []].append(skip.candidate.title)
    }
    let parts = reasons.map { localized("\($0)（\(list(titles[$0] ?? [], lang: lang))）", lang) }
    let joined = parts.joined(separator: lang == .zh ? "；" : "; ")
    return localized("跳过 \(plan.skipped.count) 个：\(joined)", lang)
  }

  /// `recipientsLine`: `发给：登录页、登录页 2、修复测试`.
  public static func recipientsLine(_ plan: Plan, lang: Lang) -> String {
    localized("发给：\(list(plan.targets.map(\.title), lang: lang))", lang)
  }

  /// The message on one line, at most 160 characters (code points, like `[...text]`).
  static func preview(_ text: String) -> String {
    let chars = Array(JSText.string(JSText.collapseWhitespace(text.utf16)).unicodeScalars)
    guard chars.count > previewChars else { return String(String.UnicodeScalarView(chars)) }
    return String(String.UnicodeScalarView(chars.prefix(previewChars))) + "…"
  }

  static func clip(_ text: String) -> String {
    let chars = Array(text.unicodeScalars)
    guard chars.count > maxDialogText else { return text }
    return String(String.UnicodeScalarView(chars.prefix(maxDialogText - 1))) + "…"
  }

  /// `batchConfirmation(plan, text)` for 发送: the message quoted, every recipient, that each spends a turn of the
  /// user's own usage, and who is skipped; nil when it reaches no session.
  public static func sendConfirmation(_ plan: Plan, text: String, lang: Lang) -> ConfirmOptions? {
    let n = plan.targets.count
    guard n > 0 else { return nil }
    let detail =
      ["“\(preview(text))”", "", recipientsLine(plan, lang: lang), localized("每个会话各算一轮，用你自己的额度。", lang)]
      + (skippedText(plan, lang: lang).map { [$0] } ?? [])
    return ConfirmOptions(
      message: clip(localized("把这段话发给 \(n) 个会话并按回车？", lang)), detail: clip(detail.joined(separator: "\n")),
      confirmLabel: localized("发送给 \(n) 个", lang), cancelLabel: localized("取消", lang))
  }

  /// `batchResultText('send', …)`: `已发送给 3 个` / `已发送给 2 个，1 个没发出去：修复登录（终端里有确认框…）`.
  public static func sendResultText(done: Int, failures: [Failure], lang: Lang) -> String {
    let head = localized("已发送给 \(done) 个", lang)
    guard !failures.isEmpty else { return head }
    let each = failures.map { localized("\($0.title)（\($0.message)）", lang) }.joined(
      separator: lang == .zh ? "；" : "; ")
    return localized("\(head)，\(failures.count) 个没发出去：\(each)", lang)
  }
}
