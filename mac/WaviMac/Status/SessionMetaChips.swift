// What the session toolbar shows of a session's hooks besides its status (PRD F11 / F24, Figma 142C / 142F / 142K):
// the todo chip and its list (session-meta/MetaChips.tsx `TodoChip`, `TodoList`), /compact beside the meter once the
// context runs high (`MetersChip`), the 定时任务 that opened the session (SessionHeader.tsx's `scheduledBy` button) and
// Claude's own timers (schedules/LoopBadge.tsx). Display only, except /compact, which puts the command into the input
// line without Enter, and the 定时任务 chip, which opens the 定时任务 sheet.
import AppKit
import SwiftUI
import WaviKit

/// `2/4 跑 auth 测试`: done of all, then the item in progress (Figma 142C); a click lists the items.
struct TodoChip: View {
  let session: String
  @Environment(StatusStore.self) private var status
  @State private var open = false

  var body: some View {
    let items = status.facts.todos[session] ?? []
    if let progress = Todos.progress(items) {
      Button {
        open.toggle()
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "checklist")
          Text(verbatim: "\(progress.done)/\(progress.total)")
            .monospacedDigit()
            .fontWeight(.medium)
          Text(verbatim: progress.current)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(maxWidth: 160, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8)
      }
      .accessibilityLabel(Text("任务 \(progress.done)/\(progress.total)：\(progress.current)"))
      .popover(isPresented: $open, arrowEdge: .bottom) {
        TodoList(items: items, done: progress.done)
      }
    }
  }
}

/// The todo popover (Figma 142C): 任务 and `N / M 已完成`, then each item with ✓, the turning glyph or an empty circle.
struct TodoList: View {
  let items: [TodoItem]
  let done: Int

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("任务").font(.system(size: 13, weight: .semibold))
        Spacer(minLength: 16)
        Text("\(done) / \(items.count) 已完成")
          .font(.system(size: 11))
          .monospacedDigit()
          .foregroundStyle(.secondary)
      }
      VStack(alignment: .leading, spacing: 6) {
        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
          let state = Todos.rowState(items, index)
          HStack(spacing: 8) {
            Group {
              switch state {
              case .done: Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
              case .current: StatusGlyph(status: .running, size: 12)
              case .pending: StatusGlyph(status: .idle, size: 12)
              }
            }
            .foregroundStyle(.secondary)
            .frame(width: 16, height: 16)
            Text(verbatim: item.text)
              .foregroundStyle(state == .done ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
              .lineLimit(1)
              .help(Text(verbatim: item.text))
          }
          .font(.system(size: 13))
        }
      }
    }
    .padding(14)
    .frame(minWidth: 280, maxWidth: 380, alignment: .leading)
  }
}

/// `/compact` beside the meter once the context is where the agent itself starts warning (Figma 142F): puts the
/// command into the input line without Enter; over a confirmation or a choice menu it says why it did not.
struct CompactButton: View {
  let session: String
  @State private var refusal: String?

  /// Shown when the session's context is high (`contextHigh`).
  static func shows(_ session: String) -> Bool {
    UsageModel.shared.contexts[session].map(UsageDisplay.contextHigh) ?? false
  }

  var body: some View {
    Button {
      refusal = CompactCommand.insert(session: session)
    } label: {
      Label {
        Text(verbatim: "/compact").fontWeight(.semibold)
      } icon: {
        Image(systemName: "rectangle.compress.vertical")
      }
      .labelStyle(.titleAndIcon)
      .font(.system(size: 13))
      .padding(.horizontal, 8)
    }
    .help(Text("把 /compact 放进输入行（不回车）"))
    .popover(isPresented: Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } }), arrowEdge: .bottom) {
      Text(verbatim: refusal ?? "")
        .font(.system(size: 13))
        .padding(12)
        .frame(maxWidth: 280)
    }
  }
}

/// session-io.ts `insertSlashCommand`: a GUI session's composer gets `/compact `; a CLI session's input line gets the
/// command the way the send protocol types one (the `/` key, then the rest), no Enter, unless a confirmation or a choice
/// menu covers it.
@MainActor
enum CompactCommand {
  #if DEBUG
    /// What was put in, by session (the checks read it).
    static var written: [(session: String, data: String)] = []
    static var dryRun = false
  #endif

  /// The reason it was not put in, or nil.
  static func insert(session: String, command: String = "/compact") -> String? {
    guard let store = TerminalFileInput.store, let record = store.session(session) else {
      return String(ui: "没有放进输入行")
    }
    if record.gui == true {
      guard let chats = TerminalFileInput.chats else { return String(ui: "没有放进输入行") }
      let chat = chats.session(session)
      let text = command + " "
      chat.draft.text =
        chat.draft.text.isEmpty
        ? text : chat.draft.text.last?.isWhitespace == true ? chat.draft.text + text : chat.draft.text + " " + text
      note(session, text)
      return nil
    }
    guard let terminals = TerminalFileInput.terminals else { return String(ui: "没有放进输入行") }
    // A plain terminal's agent is the one started in it by hand (`agentIn`); with none there is nothing to compact.
    guard let kind = SessionInput.agentIn(session, kind: record.kind) else { return nil }
    if let reason = terminals.sendRefusal(session, record.kind) { return reason }
    note(session, command)
    #if DEBUG
      if dryRun { return nil }
    #endif
    guard let io = terminals.sendIO(session) else { return String(ui: "没有放进输入行") }
    // The plan up to its wait for the echo: what comes after is Enter, which the user presses after reading.
    let steps = SendProtocol.planSend(command, kind).prefix {
      if case .waitForText = $0 { return false }
      return true
    }
    Task {
      // In the input line now, not sent: a draft like the user's (typing.ts `noteInserted`).
      if (try? await SessionInput.queue.send(session, Array(steps), io: io)) != nil {
        SessionInput.noteInserted(session)
      }
    }
    focusTerminalView(session)
    return nil
  }

  private static func note(_ session: String, _ data: String) {
    #if DEBUG
      written.append((session, data))
    #endif
  }
}

/// `由定时任务「每日依赖检查」开出` (Figma 142K): the session a 定时任务 opened; a click opens the 定时任务 sheet.
struct ScheduledByChip: View {
  let name: String
  @Environment(Overlays.self) private var overlays

  var body: some View {
    Button {
      overlays.schedules = true
    } label: {
      Label {
        Text("由定时任务「\(name)」开出").lineLimit(1)
      } icon: {
        Image(systemName: "clock")
      }
      .labelStyle(.titleAndIcon)
      .font(.system(size: 13))
      .padding(.horizontal, 8)
    }
    .walkFrame("scheduled-by:\(name)")
  }
}

/// `↻ 每 10 分钟 · Claude 的 /loop` (Figma 142K, LoopBadge.tsx): the session's own Claude timers, the first one's
/// schedule and how many; under the pointer every timer with its prompt.
struct LoopBadge: View {
  let session: String
  @Environment(StatusStore.self) private var status
  @State private var hover = false

  var body: some View {
    let crons = status.facts.crons[session] ?? []
    if let first = crons.first {
      let lang = status.lang
      HStack(spacing: 6) {
        Image(systemName: "arrow.clockwise")
        Text(verbatim: Self.text(first, count: crons.count, lang: lang))
          .lineLimit(1)
      }
      .font(.system(size: 13))
      .padding(.horizontal, 8)
      .contentShape(.rect)
      .onHover { hover = $0 }
      .popover(isPresented: $hover, arrowEdge: .bottom) {
        LoopList(crons: crons, lang: lang)
      }
      .accessibilityElement(children: .combine)
    }
  }

  static func text(_ first: SessionCron, count: Int, lang: Lang) -> String {
    let head = String(ui: "\(AgentEvents.cronLabel(first.schedule, lang: lang)) · Claude 的 /loop")
    return count > 1 ? head + " · " + String(ui: "\(count) 条") : head
  }
}

/// The /loop popover: `Claude 的 /loop · N 条`, then each timer's schedule (`一次 · …` for a one-off) and its prompt.
private struct LoopList: View {
  let crons: [SessionCron]
  let lang: Lang

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(verbatim: String(ui: "Claude 的 /loop") + " · " + String(ui: "\(crons.count) 条"))
        .font(.system(size: 13, weight: .semibold))
      ForEach(Array(crons.enumerated()), id: \.offset) { _, cron in
        let when = AgentEvents.cronLabel(cron.schedule, lang: lang)
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: cron.recurring ? when : String(ui: "一次 · \(when)"))
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
          Text(verbatim: cron.prompt)
            .font(.system(size: 13))
            .lineLimit(3)
        }
      }
    }
    .padding(14)
    .frame(minWidth: 240, maxWidth: 360, alignment: .leading)
  }
}
