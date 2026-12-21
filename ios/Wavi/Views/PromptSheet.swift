// What the agent waits for, as a sheet over its conversation (Figma 59 Mobile/PromptSheet, 61C / 61D, 63D1–63D5, 63G3;
// the plan is Figma 100, 100A / 100B): a permission request, an AskUserQuestion or a GUI session's plan. An answer goes
// back the way the Mac's own card answers (a held hook for a terminal session, the driver for a GUI one), so whichever
// side answers first, the other's card goes; answered in the terminal first, the prompt leaves the list Wavi pushes and
// the sheet goes. What it asks scrolls inside a capped area; the answers stay pinned under it, so a long command never
// pushes 允许 off screen. Put aside, a row over the composer brings it back.
import SwiftUI

/// The row over the composer for a prompt put aside, and its sheet's head: what it waits for.
func promptLabel(_ prompt: RemotePrompt) -> String {
  switch prompt.kind {
  case "permission": return String(localized: "等你确认：\(prompt.summary ?? "")")
  case "plan": return String(localized: "等你确认计划")
  default: return String(localized: "等你回答：\(prompt.questions?.first?.question ?? "")")
  }
}

struct PromptBar: View {
  let prompts: [RemotePrompt]
  @State private var hidden: String?

  var body: some View {
    let prompt = prompts.first
    // A container that exists while it is empty, so the sheet below stays attached.
    VStack(spacing: 0) {
      if let prompt, hidden == prompt.id {
        Button { hidden = nil } label: {
          HStack(spacing: 8) {
            StatusGlyph(status: .needsYou)
            Text(promptLabel(prompt))
              .font(.ui(.subheadline, medium: true)).foregroundStyle(Color.statusAttention).lineLimit(1)
            Spacer(minLength: 0)
            Icon("chevron.right", size: 14).rotationEffect(.degrees(-90)).foregroundStyle(Color.textSecondary)
          }
          .padding(.horizontal, Metric.margin)
          .frame(minHeight: Metric.touch)
          .glass(Metric.radiusField, interactive: true)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Metric.margin)
        .accessibilityHint("重新打开")
      }
    }
    .sheet(item: Binding(get: { prompt.flatMap { hidden == $0.id ? nil : $0 } }, set: { if $0 == nil, let prompt { hidden = prompt.id } })) { shown in
      PromptSheet(prompt: shown) { hidden = shown.id }
    }
  }
}

private struct PromptSheet: View {
  let prompt: RemotePrompt
  let close: () -> Void
  @State private var error: String?

  var body: some View {
    Group {
      if prompt.kind == "permission" {
        PermissionAsk(prompt: prompt, error: $error, close: close)
      } else if prompt.kind == "plan" {
        PlanAsk(prompt: prompt, error: $error, close: close)
      } else {
        QuestionAsk(prompt: prompt, error: $error, close: close)
      }
    }
  }
}

/// A sheet as tall as what it holds (the system floats it, its corners following the display's): `content` scrolls once
/// it passes `maxContent`, `actions` stay under it.
struct FittedSheet<Content: View, Actions: View>: View {
  @ViewBuilder let content: Content
  @ViewBuilder let actions: Actions
  /// About 60% of an iPhone screen.
  var maxContent: CGFloat = 480
  @State private var contentHeight: CGFloat = 240
  @State private var actionsHeight: CGFloat = 120

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        content
          .padding(.horizontal, 20)
          .padding(.top, 24)
          .padding(.bottom, 20)
          .frame(maxWidth: .infinity, alignment: .leading)
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(height: min(contentHeight, maxContent))
      // The system keeps the home indicator's inset under the sheet's content: only a little more here.
      VStack(spacing: 8) { actions }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { actionsHeight = $0 }
    }
    .presentationDetents([.height(min(contentHeight, maxContent) + actionsHeight)])
    .presentationDragIndicator(.visible)
    .presentationBackground(Color.bgSheet.opacity(0.9))
  }
}

/// Figma C8–C11: 等你确认 in the attention colour after the status glyph; at the right 已等 48s and ✕, which puts the
/// sheet aside (a row over the composer brings it back).
private struct Head: View {
  let label: String
  var since: Double?
  let close: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      StatusGlyph(status: .needsYou)
      Text(label).font(.ui(.footnote, medium: true)).foregroundStyle(Color.statusAttention)
      Spacer(minLength: 8)
      if let since {
        TimelineView(.periodic(from: .now, by: 1)) { context in
          Text("已等 \(shortAge(context.date.timeIntervalSince1970 * 1000 - since))")
            .font(.ui(.footnote)).monospacedDigit().foregroundStyle(Color.textSecondary)
        }
      }
      Button(action: close) {
        Icon("xmark", size: 12, weight: .semibold).foregroundStyle(Color.textSecondary)
          .frame(width: 30, height: 30).background(Color.fillStrong, in: Circle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("收起")
    }
  }
}

/// Figma C8–C11: whose question it is — the agent's mark, the session's title and branch — under what it asks.
private struct SessionLine: View {
  let session: String
  @Environment(AppModel.self) private var model

  var body: some View {
    if let s = model.session(session) {
      HStack(spacing: 6) {
        AgentMark(agent: s.agent, size: 14)
        Text([s.title, s.branch].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
          .font(.ui(.footnote)).foregroundStyle(Color.textSecondary).lineLimit(1)
      }
    }
  }
}

/// The pinned part when this phone cannot answer (the request is not held for it).
private struct TerminalOnly: View {
  let text: String
  let close: () -> Void

  var body: some View {
    Text(text).font(.ui(.subheadline)).foregroundStyle(Color.textSecondary).multilineTextAlignment(.center).frame(maxWidth: .infinity)
    Button("知道了", action: close).buttonStyle(.wavi)
  }
}

/// What a button shows while its answer is on the way: a turning arc in its label's colour.
private func busyLabel(_ label: String, busy: Bool, primary: Bool) -> some View {
  Group { if busy { Spinner(color: primary ? .solidOn : .textPrimary) } else { Text(label).lineLimit(1) } }
}

struct PermissionAsk: View {
  let prompt: RemotePrompt
  @Binding var error: String?
  let close: () -> Void
  @Environment(AppModel.self) private var model
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var busy: String?
  /// Figma C9: 拒绝 turned the buttons into a field for why, in place.
  @State var denying = false
  @State private var reason = ""
  @FocusState private var reasonFocused: Bool

  var body: some View {
    let input = prompt.input ?? [:]
    let agent = model.session(prompt.sessionId).map { Shared.agent($0.agent).name } ?? ""
    FittedSheet {
      VStack(alignment: .leading, spacing: 12) {
        Head(label: String(localized: "等你确认"), since: prompt.createdAt, close: close)
        Text(permissionAsk(prompt.tool ?? "", agent: model.session(prompt.sessionId)?.agent)).font(.ui(.title2)).foregroundStyle(Color.textPrimary)
        Text(permissionSubject(input, summary: prompt.summary ?? "")).font(.mono()).foregroundStyle(Color.textPrimary).lineLimit(8)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 12)
          .padding(.vertical, 12)
          .background(Color.bgGrouped, in: RoundedRectangle(cornerRadius: Metric.radiusControl))
        if let description = input["description"]?.string { Text(description).font(.ui(.callout)).foregroundStyle(Color.textSecondary) }
        SessionLine(session: prompt.sessionId)
      }
    } actions: {
      if prompt.answerable && denying {
        if let error { Notice(tone: .danger, message: error) }
        TextField("拒绝的理由（可以不写）", text: $reason, axis: .vertical)
          .font(.ui(.body))
          .lineLimit(2...5)
          .focused($reasonFocused)
          .padding(12)
          .background(Color.bgGrouped, in: RoundedRectangle(cornerRadius: Metric.radiusControl))
          .overlay(RoundedRectangle(cornerRadius: Metric.radiusControl).strokeBorder(Color.accentColor, lineWidth: reasonFocused ? 1.5 : 0))
          .onAppear { reasonFocused = true }
        HStack(spacing: 8) {
          Button("取消") { denying = false }.buttonStyle(.wavi).disabled(busy != nil)
          answerButton(agent.isEmpty ? String(localized: "拒绝") : String(localized: "拒绝并告诉 \(agent)"), "deny", danger: true,
            message: reason.trimmingCharacters(in: .whitespacesAndNewlines))
        }
      } else if prompt.answerable {
        if let error { Notice(tone: .danger, message: error) }
        // Side by side, 允许 on the right (46″); one above the other, 允许 first, once the text is too big for two.
        if typeSize.isAccessibilitySize {
          answerButton(String(localized: "允许"), "allow-once", primary: true)
          denyButton
        } else {
          HStack(spacing: 8) {
            denyButton
            answerButton(String(localized: "允许"), "allow-once", primary: true)
          }
        }
        if prompt.canAllowAlways == true {
          Button(allowAlwaysLabel(prompt.allowAlways?.rules)) { send("allow-always") }
            .font(.ui(.subheadline))
            .frame(minHeight: Metric.touch)
            .disabled(busy != nil)
        }
      } else {
        TerminalOnly(text: String(localized: "这个确认只能在 Mac 的终端里回答"), close: close)
      }
    }
  }

  private var denyButton: some View {
    Button { denying = true } label: { Text("拒绝").lineLimit(1) }
      .buttonStyle(.wavi(tinted: true))
      .disabled(busy != nil)
  }

  private func send(_ decision: String, message: String? = nil) {
    busy = decision
    error = nil
    Task {
      let result = await model.answer(prompt, .permission(prompt: prompt.id, decision: decision, message: message.flatMap { $0.isEmpty ? nil : $0 }))
      busy = nil
      if let failure = result.error { error = String(localized: "没有送到 Mac：\(failure)") } else { close() }
    }
  }

  private func answerButton(_ label: String, _ decision: String, primary: Bool = false, danger: Bool = false, message: String? = nil) -> some View {
    Button { send(decision, message: message) } label: {
      busyLabel(label, busy: busy == decision, primary: primary || danger)
    }
    .buttonStyle(.wavi(primary: primary, danger: danger))
    .disabled(busy != nil)
  }
}

/// Figma 100A / 100B (approved 2026-11-19): a GUI session's plan. The same parts as the other two sheets — the head with
/// the wait time, the title and the plan (Markdown, as the Mac's card draws it) in the capped scrolling area, the answers
/// pinned under it. Three buttons, stacked full width in the Mac plan card's order: 批准并自动接受编辑 first (the primary
/// one), then 批准，编辑时问我, then 继续规划.
struct PlanAsk: View {
  let prompt: RemotePrompt
  @Binding var error: String?
  let close: () -> Void
  @Environment(AppModel.self) private var model
  @State private var busy: String?

  var body: some View {
    let parts = planParts(prompt.plan ?? "")
    FittedSheet {
      VStack(alignment: .leading, spacing: 12) {
        Head(label: String(localized: "等你确认计划"), since: prompt.createdAt, close: close)
        Text(parts.title).font(.ui(.title2)).foregroundStyle(Color.textPrimary)
        // A sheet inherits the session page's environment: a chip would push the file page behind the sheet.
        if !parts.body.isEmpty {
          MarkdownText(text: parts.body).environment(\.fileSession, nil)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.bgGrouped, in: RoundedRectangle(cornerRadius: Metric.radiusControl))
        }
        SessionLine(session: prompt.sessionId)
      }
    } actions: {
      if prompt.answerable {
        if let error { Notice(tone: .danger, message: error) }
        decisionButton(String(localized: "批准并自动接受编辑"), "approve-auto", primary: true)
        decisionButton(String(localized: "批准，编辑时问我"), "approve-ask", tinted: true)
        decisionButton(String(localized: "继续规划"), "keep-planning", plain: true)
      } else {
        TerminalOnly(text: String(localized: "这个计划只能在 Mac 上回答"), close: close)
      }
    }
  }

  /// Figma C11: the primary answer filled, the second on the plain fill, 继续规划 as text alone.
  @ViewBuilder private func decisionButton(_ label: String, _ decision: String, primary: Bool = false, tinted: Bool = false, plain: Bool = false) -> some View {
    let button = Button { decide(decision) } label: { busyLabel(label, busy: busy == decision, primary: primary) }
    if plain {
      button.buttonStyle(.plain).font(.ui(.callout, medium: true)).foregroundStyle(Color.link)
        .frame(maxWidth: .infinity, minHeight: Metric.touch).disabled(busy != nil)
    } else {
      button.buttonStyle(.wavi(primary: primary, tinted: tinted)).disabled(busy != nil)
    }
  }

  private func decide(_ decision: String) {
    busy = decision
    error = nil
    Task {
      let result = await model.answer(prompt, .plan(prompt: prompt.id, decision: decision))
      busy = nil
      if let failure = result.error { error = String(localized: "没有送到 Mac：\(failure)") } else { close() }
    }
  }
}

/// Figma C10: one question at a time — 等你回答 · 1/2, the question, its options in one grouped list (其他 is a field of its
/// own: typing in it picks it), whose question it is, then 跳过 and 下一题; the last one's button sends every answer.
/// 跳过 answers none of them, as the desktop card's 跳过: a GUI session's agent is told so, a terminal's call declined.
struct QuestionAsk: View {
  let prompt: RemotePrompt
  @Binding var error: String?
  let close: () -> Void
  @Environment(AppModel.self) private var model
  @State private var chosen: [Int: [String]] = [:]
  @State private var other: [Int: String] = [:]
  @State private var page = 0
  @State private var busy: String?
  private static let otherKey = "\u{0}other"

  var body: some View {
    let questions = prompt.questions ?? []
    let index = min(page, max(0, questions.count - 1))
    FittedSheet {
      VStack(alignment: .leading, spacing: 16) {
        Head(label: questions.count > 1 ? String(localized: "等你回答 · \(index + 1)/\(questions.count)") : String(localized: "等你回答"),
          since: prompt.createdAt, close: close)
        if questions.indices.contains(index) {
          let q = questions[index]
          Text(q.question).font(.ui(.title2)).foregroundStyle(Color.textPrimary)
          options(index, q)
        }
        SessionLine(session: prompt.sessionId)
      }
    } actions: {
      if prompt.answerable {
        if let error { Notice(tone: .danger, message: error) }
        HStack(spacing: 8) {
          Button { send(questions, skip: true) } label: { busyLabel(String(localized: "跳过"), busy: busy == "skip", primary: false) }
            .buttonStyle(.wavi(tinted: true))
            .disabled(busy != nil)
          if index < questions.count - 1 {
            Button("下一题") { page = index + 1 }.buttonStyle(.wavi(primary: true)).disabled(answer(index) == nil)
          } else {
            Button { send(questions, skip: false) } label: { busyLabel(String(localized: "提交"), busy: busy == "submit", primary: true) }
              .buttonStyle(.wavi(primary: true))
              .disabled(busy != nil || !questions.indices.allSatisfy { answer($0) != nil })
          }
        }
      } else {
        TerminalOnly(text: String(localized: "这个问题只能在 Mac 的终端里回答"), close: close)
      }
    }
  }

  private func send(_ questions: [AgentQuestion], skip: Bool) {
    busy = skip ? "skip" : "submit"
    error = nil
    Task {
      let answers = skip ? [:] : Dictionary(questions.enumerated().map { ($0.element.question, answer($0.offset) ?? "") }, uniquingKeysWith: { a, _ in a })
      let result = await model.answer(prompt, .answer(prompt: prompt.id, answers: answers))
      busy = nil
      if let failure = result.error { error = String(localized: "没有送到 Mac：\(failure)") } else { close() }
    }
  }

  /// One grouped list (Figma C10): rows 12 / 16, a hairline from the text's start, 其他 last as a field.
  private func options(_ index: Int, _ q: AgentQuestion) -> some View {
    VStack(spacing: 0) {
      ForEach(Array(q.options.enumerated()), id: \.offset) { i, option in
        if i > 0 { divider }
        optionRow(index, q, option.label, description: option.description)
      }
      divider
      otherRow(index, q)
    }
    .background(Color.bgGrouped, in: RoundedRectangle(cornerRadius: Metric.radiusGroup))
  }

  private var divider: some View { Rectangle().fill(Color.hairline).frame(height: 1).padding(.leading, 48) }

  private func toggle(_ index: Int, _ q: AgentQuestion, _ label: String) {
    guard prompt.answerable else { return }
    let now = chosen[index, default: []]
    let on = now.contains(label)
    chosen[index] = q.multiSelect ? (on ? now.filter { $0 != label } : now + [label]) : [label]
  }

  private func optionRow(_ index: Int, _ q: AgentQuestion, _ label: String, description: String?) -> some View {
    let on = chosen[index, default: []].contains(label)
    return Button { toggle(index, q, label) } label: {
      HStack(alignment: .top, spacing: 12) {
        Radio(on: on, multi: q.multiSelect)
        VStack(alignment: .leading, spacing: 2) {
          Text(label).font(.ui(.callout)).foregroundStyle(Color.textPrimary)
          if let description { Text(description).font(.ui(.footnote)).foregroundStyle(Color.textSecondary) }
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, Metric.margin)
      .padding(.vertical, 12)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(on ? .isSelected : [])
  }

  /// 其他：写下你的做法 — the radio picks it, and so does typing in it; emptied, a single choice lets it go.
  private func otherRow(_ index: Int, _ q: AgentQuestion) -> some View {
    let on = chosen[index, default: []].contains(Self.otherKey)
    return HStack(alignment: .center, spacing: 12) {
      Button { toggle(index, q, Self.otherKey) } label: { Radio(on: on, multi: q.multiSelect) }
        .buttonStyle(.plain)
        .accessibilityLabel("其他")
        .accessibilityAddTraits(on ? .isSelected : [])
      TextField("其他：写下你的做法", text: Binding(get: { other[index] ?? "" }, set: { text in
        other[index] = text
        let picked = chosen[index, default: []].contains(Self.otherKey)
        if !text.isEmpty && !picked { toggle(index, q, Self.otherKey) }
      }), axis: .vertical)
        .font(.ui(.callout)).foregroundStyle(Color.textPrimary)
        .disabled(!prompt.answerable)
    }
    .padding(.horizontal, Metric.margin)
    .padding(.vertical, 12)
  }

  private func answer(_ index: Int) -> String? {
    let picked = chosen[index, default: []].map { $0 == Self.otherKey ? (other[index] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : $0 }.filter { !$0.isEmpty }
    return picked.isEmpty ? nil : picked.joined(separator: ", ")
  }
}

/// Figma 59 Mobile/Radio, C10: a ring (single) or a rounded square (multi), solid with a check when chosen.
private struct Radio: View {
  let on: Bool
  let multi: Bool
  @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: multi ? 5 : 10)
    ZStack {
      if on {
        shape.fill(Color.solidFill)
        Icon("checkmark", size: multi ? 14 : 12, weight: .bold).foregroundStyle(Color.solidOn).dynamicTypeSize(.large)
      } else {
        shape.strokeBorder(Color.lineStrong, lineWidth: 1.5)
      }
    }
    .frame(width: 20, height: 20)
    // Grows with the text as one piece (the check inside is not scaled again).
    .scaleEffect(scale)
    .frame(width: 20 * scale, height: 20 * scale)
    .accessibilityHidden(true)
  }
}
