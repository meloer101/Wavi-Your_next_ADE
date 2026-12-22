// 会话页 · 聊天视图 (Figma 61B, states 62F and 63C1–63C4): the session's conversation from its transcript, newest at the
// bottom; what the agent is doing right now (its text reaches the transcript only once a block is written, PRD §6.16);
// the composer floating over it as glass; and the sheet for what it waits for. The 变更 capsule opens Git · 变更.
import SwiftUI

struct SessionView: View {
  let id: String
  @Environment(AppModel.self) private var model
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var changed: Int?
  /// Figma 98′: the message flying in from the composer, over the conversation and the composer.
  @State private var flight: Shot?

  var body: some View {
    let session = model.session(id)
    Group {
      if let session, session.terminal == true {
        TerminalFeed(session: session)
      } else if let session {
        feed(session)
      } else if model.isOpen {
        EmptyState(title: String(localized: "这个会话已经不在 Mac 上"), action: String(localized: "回到会话列表")) { model.showList() }
      } else {
        EmptyState(title: model.connection.text, action: String(localized: "重试")) { model.wake() }
      }
    }
    .background(Color.bgApp)
    .navigationBarTitleDisplayMode(.inline)
    // The conversation has its own composer at the bottom: the 会话 / 看板 bar stays on the lists.
    .toolbarVisibility(.hidden, for: .tabBar)
    .toolbar {
      ToolbarItem(placement: .principal) { title(session) }
      if let changed {
        ToolbarItem(placement: .topBarTrailing) {
          NavigationLink(value: Route.changes(id)) {
            HStack(spacing: 6) {
              Image(systemName: "arrow.trianglehead.branch")
              Text("\(changed)").monospacedDigit()
            }
            .font(.ui(.subheadline, medium: true))
          }
          .accessibilityLabel("变更")
        }
      }
      if let session {
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) { SessionMenu(session: session) }
      }
    }
    // Coming back from a tool, Git · 变更 or the camera, the feed is still the one on screen (RootView unwatches when the
    // session leaves the navigation path).
    .task(id: id) { if model.watching != id { await model.watch(id) } }
    .task(id: model.isOpen) {
      guard model.isOpen, let data = await model.call(.changes(session: id)).decode(GitChanges.self) else { return }
      changed = data.uncommitted.count + data.committed.count
    }
  }

  /// Session Title `2623:175`: the status glyph and the name, 项目 · 分支 under them.
  private func title(_ session: RemoteSession?) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 4) {
        if let session { StatusGlyph(status: session.status) }
        Text(session?.title ?? String(localized: "会话")).font(.ui(.headline)).foregroundStyle(Color.textPrimary).lineLimit(1)
      }
      if let session {
        let project = model.sessions.projects.first { $0.id == session.projectId }?.name
        let place = [project, session.branch].compactMap { $0 }.joined(separator: " · ")
        if !place.isEmpty { Text(place).font(.ui(.caption)).foregroundStyle(Color.textSecondary).lineLimit(1) }
      }
    }
    .accessibilityElement(children: .combine)
  }

  private func feed(_ session: RemoteSession) -> some View {
    let conversation = model.conversation
    let prompts = model.prompts.filter { $0.sessionId == id }.sorted { $0.createdAt < $1.createdAt }
    return ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        if conversation?.loading == true { Spinner(color: .textSecondary).frame(maxWidth: .infinity).accessibilityLabel("正在读取更早的消息") }
        let now = conversation?.now ?? FeedNow()
        let items = (conversation?.feed.items ?? []) + writing(now)
        let blocks = transcriptBlocks(items, receipts: model.receipts[id] ?? [],
          turnOpen: session.status == .running || session.status == .needsYou, waiting: waitingToolId(items, prompts: prompts))
        let runCall = runRowCall(items, running: session.status == .running, action: session.action)
        ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
          VStack(alignment: .leading, spacing: 8) {
            // A fold carries the mark on its own row (104B1); the other blocks have it above them.
            let starts = startsTurn(blocks, at: index)
            if starts, !isFold(block) { AgentAvatar(agent: session.agent) }
            BlockRow(block: block, session: id, agent: starts ? session.agent : nil, runCall: runCall)
          }
          .onAppear { if index == 0 { Task { await model.loadOlder() } } }
        }
        let sending = (model.sending[id] ?? []).filter { !$0.over || items.isEmpty }
        // Away while the agent writes: its words are the sign (the Mac's `runRow`).
        let run = now.live?.kind == "text" ? nil : runRow(session: session, turnStart: model.turnStarts[id],
          sending: sending.filter { !$0.over }.map(\.item), lastIsUser: blocks.last.map(isUser) ?? true)
        // A running turn's row ends its turn, above messages sent meanwhile (they wait on the Mac); a message that
        // starts a turn has the row under it.
        if session.status == .running, let run { RunTurn(run: run, agent: session.agent) }
        ForEach(now.queued) { waiting in
          UserRow(item: ChatItem(kind: "user", id: waiting.id, at: 0, text: waiting.text), session: id).opacity(0.6)
        }
        ForEach(sending) { out in
          let item = out.item
          SendingRow(item: item, session: id, flying: flight?.item.id == item.id,
                     land: model.launch?.id == item.id || flight?.item.id == item.id ? { land(item, words: $0) } : nil)
        }
        if session.status != .running, let run { RunTurn(run: run, agent: session.agent) }
        if now.starting { StartingRow(agent: session.agent) }
      }
      .padding(.horizontal, Metric.margin)
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
      // Taps on the conversation put the keyboard away (a short one does not scroll, so dragging cannot).
      .contentShape(Rectangle())
      .onTapGesture { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
    }
    // A short conversation starts at the top; a long one opens at its end and stays there as it grows.
    .defaultScrollAnchor(.top, for: .alignment)
    .defaultScrollAnchor(.bottom, for: .initialOffset)
    .defaultScrollAnchor(.bottom, for: .sizeChanges)
    // 46′: text never runs under the title; the system's harder edge instead of the soft blur.
    .scrollEdgeEffectStyle(.hard, for: .top)
    .scrollDismissesKeyboard(.interactively)
    .safeAreaBar(edge: .top) {
      LinkNotice()
    }
    .safeAreaBar(edge: .bottom) {
      VStack(spacing: 8) {
        // While the turn runs or waits: a list the agent left unfinished when it stopped is not a live one.
        if session.status == .running || session.status == .needsYou, let todos = openTodos(conversation?.feed.items ?? []) {
          TodoBar(todos: todos)
        }
        if model.isOpen, let failure = conversation?.now.failure {
          Notice(tone: .danger, message: failure, action: String(localized: "重试")) {
            Task { _ = await model.call(.restart(session: id)) }
          }
          .padding(.horizontal, Metric.margin)
        }
        PromptBar(prompts: prompts)
        Composer(remote: session)
      }
    }
    .overlay(alignment: .topLeading) {
      GeometryReader { proxy in
        if let flight {
          let origin = proxy.frame(in: .global).origin
          FlyingCopy(shot: flight, session: id) { if self.flight?.item.id == flight.item.id { self.flight = nil } }
            .offset(x: flight.words.minX - 12 - origin.x, y: flight.words.minY - 8 - origin.y)
        }
      }
      .allowsHitTesting(false)
    }
  }

  /// What the agent is writing as the conversation's last item, so it folds the steps before it as the finished words will.
  /// A thought still running is the run row's 思考中.
  private func writing(_ now: FeedNow) -> [ChatItem] {
    guard let live = now.live, live.kind == "text", !live.text.isEmpty else { return [] }
    return [ChatItem(kind: "text", id: "live", at: Date().timeIntervalSince1970 * 1000, text: live.text)]
  }

  /// Figma 98′ / 98D: where the message just sent landed (its words, global points). The first time, it flies in from
  /// where it was in the composer or fades in; while it flies, the place it lands moves with the conversation.
  private func land(_ item: ChatItem, words: CGRect) {
    if flight?.item.id == item.id {
      flight?.words = words
      return
    }
    guard let launch = model.launch, launch.id == item.id else { return }
    model.launched(item.id)
    let line = UIFont.preferredFont(forTextStyle: .callout).lineHeight + 5
    if case .fly(let dx, let dy) = Flight.of(from: launch.from, to: words.origin, height: words.height, line: line, reduced: reduceMotion) {
      flight = Shot(item: item, words: words, dx: dx, dy: dy)
    }
  }
}

/// Without a link the page stays as it was, under a line that says so (62F, T4).
struct LinkNotice: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    if !model.isOpen {
      Group {
        if model.link == .connecting {
          Notice(tone: .info, message: model.connection.text)
        } else {
          Notice(tone: .warning, message: model.connection.text, action: String(localized: "重试")) { model.wake() }
        }
      }
      .padding(.horizontal, Metric.margin)
      .padding(.bottom, 4)
    }
  }
}

/// A message flying in (Figma 98′): what it is, where its words land, and how far off it starts.
private struct Shot {
  let item: ChatItem
  var words: CGRect
  let dx: CGFloat
  let dy: CGFloat
}

/// Figma 98′ / 98D: a copy of the bubble that springs from the composer to where the message lands (--motion-spring:
/// ζ 0.7, 380 ms), its fill coming in from 60 ms (200 ms ease-out); drawn at the 60% of a message still sending.
private struct FlyingCopy: View {
  let shot: Shot
  let session: String
  let done: () -> Void
  @State private var home = false
  @State private var filled = false

  var body: some View {
    UserBubble(item: shot.item, session: session, filled: filled)
      .frame(width: shot.words.width + 24, alignment: .leading)
      .offset(x: home ? 0 : shot.dx, y: home ? 0 : shot.dy)
      .opacity(0.6)
      .accessibilityHidden(true)
      .onAppear {
        withAnimation(.spring(duration: 0.38, bounce: 0.3)) { home = true } completion: { done() }
        withAnimation(.easeOut(duration: 0.2).delay(0.06)) { filled = true }
      }
  }
}

/// A message of yours on its way to the Mac: drawn at once at 60% until the transcript has it, fading in (150 ms). The
/// one just sent reports where its words land (`land`); while its copy flies (`flying`) only the picture shows, fading
/// in from 60 ms (Figma 98′).
private struct SendingRow: View {
  let item: ChatItem
  let session: String
  let flying: Bool
  let land: ((CGRect) -> Void)?
  @State private var shown = false
  @State private var pictured = false

  var body: some View {
    UserRow(item: item, session: session, bubble: flying ? 0 : 1, picture: pictured ? 1 : 0, onWords: land)
      .opacity(shown ? 0.6 : 0)
      .onAppear {
        withAnimation(.easeOut(duration: 0.15)) { shown = true }
        withAnimation(.easeOut(duration: 0.2).delay(0.06)) { pictured = true }
      }
  }
}

/// What you sent: your picture alone on its row, the bubble under it on the right (Figma 61B).
private struct UserRow: View {
  let item: ChatItem
  let session: String
  var bubble: Double = 1
  var picture: Double = 1
  /// The time and copy under the bubble (104B1): on the conversation's own rows, not on a message still sending.
  var meta = false
  var onWords: ((CGRect) -> Void)?

  var body: some View {
    VStack(alignment: .trailing, spacing: 8) {
      MyAvatarView().opacity(picture)
      HStack {
        Spacer(minLength: 48)
        UserBubble(item: item, session: session, onWords: onWords).opacity(bubble)
      }
      if meta { MessageMeta(item: item) }
    }
    .frame(maxWidth: .infinity, alignment: .trailing)
  }
}

/// Your words (and how many pictures, and which files, went with them) in the bubble. `filled` off: the words without the fill (a copy
/// taking off from the composer, Figma 98′A). `onWords`: where the words are on screen, as they move.
private struct UserBubble: View {
  let item: ChatItem
  let session: String
  var filled = true
  var onWords: ((CGRect) -> Void)?

  var body: some View {
    let words = VStack(alignment: .leading, spacing: 4) {
      if let text = item.text, !text.isEmpty { UserText(text: text, key: "\(session)/\(item.id)") }
      if let images = item.images, images > 0 { Text("\(images) 张图片").font(.ui(.footnote)).foregroundStyle(Color.textSecondary) }
      ForEach(item.attached ?? [], id: \.self) { name in
        Label(name, systemImage: "doc").font(.ui(.footnote)).foregroundStyle(Color.textSecondary).lineLimit(1)
      }
    }
    Group {
      if let onWords {
        words.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onWords($0) }
      } else {
        words
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(Color.fillStrong.opacity(filled ? 1 : 0), in: RoundedRectangle(cornerRadius: Metric.radiusGroup))
  }
}

/// The run row with the agent's mark above it when it starts the turn.
private struct RunTurn: View {
  let run: RunRow
  let agent: String

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if run.startsTurn { AgentAvatar(agent: agent) }
      RunLine(run: run)
    }
  }
}

/// Figma 91′: what the agent does now (or 思考中) and the turn's clock, a changed digit rolling into place.
private struct RunLine: View {
  let run: RunRow
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 8) {
      Text(run.action ?? String(localized: "思考中")).font(.ui(.subheadline)).lineLimit(1)
      TimelineView(.periodic(from: .now, by: 0.1)) { context in
        let clock = runClock(context.date.timeIntervalSince1970 * 1000 - run.since)
        Text(clock).font(.mono(.footnote)).monospacedDigit()
          .contentTransition(reduceMotion ? .identity : .numericText())
          .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: clock)
          .accessibilityHidden(true)
      }
    }
    .foregroundStyle(Color.textPrimary)
  }
}

/// The agent's first block after a message of the user's (or the first on screen) carries its mark above it.
private func isUser(_ block: TranscriptBlock) -> Bool { if case .item(let item) = block { item.kind == "user" } else { false } }

private func isFold(_ block: TranscriptBlock) -> Bool { if case .fold = block { true } else { false } }

private func startsTurn(_ blocks: [TranscriptBlock], at index: Int) -> Bool {
  if case .receipt = blocks[index] { return false }
  guard !isUser(blocks[index]) else { return false }
  return index == 0 || isUser(blocks[index - 1])
}

/// The session's agent is starting on the Mac.
struct StartingRow: View {
  let agent: String

  var body: some View {
    HStack(spacing: 8) {
      Spinner(color: .textSecondary)
      Text("正在启动 \(Shared.agent(agent).name)").font(.ui(.subheadline)).foregroundStyle(Color.textSecondary)
    }
    .accessibilityElement(children: .combine)
  }
}

/// The agent's mark (20, in its colours), alone on its row where its turn starts.
struct AgentAvatar: View {
  let agent: String
  @ScaledMetric(relativeTo: .body) private var side: CGFloat = 20

  var body: some View {
    AgentMark(agent: agent, size: side)
  }
}

/// My avatar, alone on its row on the right; nothing when none is set (Figma 64A).
private struct MyAvatarView: View {
  @ScaledMetric(relativeTo: .body) private var scaled: CGFloat = 24

  var body: some View {
    // The same floor as the agent's avatar, so the two match.
    let side = max(24, scaled)
    if let image = MyAvatar.shared.image {
      Image(uiImage: image).resizable().scaledToFill().frame(width: side, height: side).clipShape(Circle())
        .accessibilityHidden(true)
    }
  }
}

/// One block of the conversation (Figma 62E): an item, a summary of steps, a turn's totals or an answer.
struct BlockRow: View {
  let block: TranscriptBlock
  let session: String
  /// The agent whose mark goes beside a fold that starts its turn.
  var agent: String?
  /// A fold drawn open (the screenshots of 104B2).
  var foldOpen = false
  /// A summary drawn open (the screenshots of 122′B).
  var stepsOpen = false
  /// The call the run row names.
  var runCall: String?

  var body: some View {
    switch block {
    case .item(let item): FeedRow(item: item, session: session)
    case .fold(let fold): FoldRow(fold: fold, session: session, agent: agent, open: foldOpen)
    case .reply(let item, let meta):
      VStack(alignment: .leading, spacing: 8) {
        MarkdownText(text: item.text ?? "")
        if meta { MessageMeta(item: item) }
      }
    case .steps(let run): StepsRow(run: run, session: session, open: stepsOpen, runCall: runCall)
    case .turn(let turn):
      VStack(alignment: .leading, spacing: 8) {
        NavigationLink(value: Route.turn(session: session, tools: turn.tools)) { TurnRow(turn: turn) }.buttonStyle(.plain)
        if let reply = turn.reply { MessageMeta(item: reply) }
      }
    case .receipt(let receipt): ReceiptRow(receipt: receipt)
    }
  }
}

private struct ReceiptRow: View {
  let receipt: Receipt

  var body: some View {
    HStack(spacing: 8) {
      Icon(receipt.onPhone ? "iphone" : "apple.terminal", size: 14)
      Text(receipt.text).font(.ui(.footnote)).lineLimit(1)
    }
    .foregroundStyle(Color.textSecondary)
    .frame(maxWidth: .infinity)
    .padding(.vertical, 4)
    .accessibilityElement(children: .combine)
  }
}

/// Under a message of yours and under a finished turn's reply (Figma 104B): when it was written, and a button that copies
/// its text (a reply's Markdown source). Right-aligned under your bubble, left-aligned under a reply.
private struct MessageMeta: View {
  let item: ChatItem
  @State private var copies = 0
  @AppStorage("haptics.enabled") private var haptics = true

  var body: some View {
    HStack(spacing: 8) {
      Text(messageTime(item.at, now: Date().timeIntervalSince1970 * 1000)).font(.ui(.caption)).monospacedDigit()
      Button {
        UIPasteboard.general.string = item.text ?? ""
        copies += 1
      } label: {
        Icon("document.on.document", size: 16).frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(String(localized: "复制"))
      .sensoryFeedback(trigger: copies) { _, _ in haptics ? .impact(weight: .light) : nil }
    }
    .foregroundStyle(Color.textSecondary)
    .frame(maxWidth: .infinity, alignment: item.kind == "user" ? .trailing : .leading)
  }
}

/// Figma 104B1 / 104B2: a finished turn's process as one line, 「工作了 1 分 15 秒 ›」, with the agent's mark on the same row
/// when it starts the turn; opened, the process in an inset box, in order.
struct FoldRow: View {
  let fold: TurnFold
  let session: String
  let agent: String?
  @State private var open: Bool

  init(fold: TurnFold, session: String, agent: String?, open: Bool = false) {
    self.fold = fold
    self.session = session
    self.agent = agent
    _open = State(initialValue: open)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button { open.toggle() } label: {
        HStack(spacing: 8) {
          if let agent { AgentAvatar(agent: agent) }
          Text(workedFor(fold.ms)).font(.ui(.subheadline))
          Icon("chevron.right", size: 14).rotationEffect(.degrees(open ? 90 : 0))
        }
        .foregroundStyle(Color.textSecondary)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(workedFor(fold.ms))
      .accessibilityValue(open ? String(localized: "已展开") : String(localized: "已收起"))
      if open {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(fold.entries) { entry in
            switch entry {
            case .item(let item) where item.kind == "text":
              Text(item.text ?? "").font(.ui(.subheadline)).lineSpacing(4).foregroundStyle(Color.textSecondary).padding(.vertical, 4)
            case .steps(let run): StepsRow(run: run, session: session)
            case .item(let item) where item.kind == "tool":
              NavigationLink(value: Route.tool(session: session, item: item.id)) { ToolLine(item: item, compact: true) }.buttonStyle(.plain)
            case .item(let item): FeedRow(item: item, session: session)
            case .receipt(let receipt): ReceiptRow(receipt: receipt)
            default: EmptyView()
            }
          }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.bgGrouped, in: RoundedRectangle(cornerRadius: Metric.radiusControl))
      }
    }
  }
}

extension EnvironmentValues {
  /// The tool rows' words; the screenshots bring their own table.
  @Entry var toolText = ToolText.current
}

/// The thinking and calls between two of the agent's texts as one line (Figma 122′): › follows the words, `+N −M` and
/// the failures end the row, and the call running now is swept by light. A run that is one call opens its detail; others
/// open a row each beside a hairline, and a lone thought its text. Nothing is cut: long words wrap.
private struct StepsRow: View {
  let run: StepRun
  let session: String
  let runCall: String?
  @State private var open: Bool
  @Environment(\.toolText) private var words

  init(run: StepRun, session: String, open: Bool = false, runCall: String? = nil) {
    self.run = run
    self.session = session
    self.runCall = runCall
    _open = State(initialValue: open)
  }

  var body: some View {
    if let call = run.onlyCall {
      NavigationLink(value: Route.tool(session: session, item: call.id)) { line(open: false) }.buttonStyle(.plain)
    } else {
      VStack(alignment: .leading, spacing: 4) {
        Button { open.toggle() } label: { line(open: open) }
          .buttonStyle(.plain)
          .disabled(!run.openable)
          .accessibilityValue(open ? String(localized: "已展开") : String(localized: "已收起"))
        if open, run.openable {
          if let thought = run.loneThought {
            ThoughtText(text: thought.text)
          } else {
            steps
          }
        }
      }
    }
  }

  private func line(open: Bool) -> some View {
    let summary = words.summary(run, runCall: runCall)
    // `+N −M` and the failures stay at the trailing edge, on the words' first line.
    return HStack(alignment: .firstTextBaseline, spacing: 6) {
      SummaryWords(summary: summary, sweepHead: run.running && run.calls.count == 1, chevron: run.openable ? (open ? "chevron.down" : "chevron.right") : nil)
        .frame(maxWidth: .infinity, alignment: .leading)
      Counts(added: run.added, removed: run.removed).fixedSize()
      if let failed = summary.failed { Text(failed).font(.ui(.subheadline)).foregroundStyle(Color.statusError).fixedSize() }
    }
    .foregroundStyle(Color.textSecondary)
    .padding(.vertical, 4)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }

  private var steps: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(run.items) { item in
        if item.kind == "tool" {
          NavigationLink(value: Route.tool(session: session, item: item.id)) { StepLine(item: item) }.buttonStyle(.plain)
        } else {
          ThoughtRow(item: item)
        }
      }
    }
    .padding(.leading, 15)
    .overlay(alignment: .leading) { Color.hairline.frame(width: 1) }
    .padding(.leading, 6)
  }
}

/// A summary's words as one text that wraps: the words or 「动词 目标」, the call running now after them, and › right
/// after the last word.
private struct SummaryWords: View {
  let summary: StepSummary
  let sweepHead: Bool
  let chevron: String?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .body) private var side: CGFloat = 14

  var body: some View {
    let sweeping = (sweepHead || summary.live != nil) && !reduceMotion
    // Built once, not on each frame; the clock only runs while something is swept.
    let words = text
    TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !sweeping)) { context in
      words.textRenderer(SweepRenderer(phase: sweeping ? context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) / 2 : nil))
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  private var text: Text {
    var out: Text
    switch summary.head {
    case .words(let words): out = Text(words).font(.ui(.subheadline))
    case .call(let call): out = sweepHead ? swept(phrase(call)) : phrase(call)
    }
    if let live = summary.live {
      out = Text("\(out)\(Text(verbatim: " · ").font(.ui(.subheadline)))\(swept(phrase(live)))")
    }
    guard let chevron, let image = Self.image(chevron, side: side) else { return out }
    // Joined without a break, so › does not start a line of its own.
    return Text("\(out)\u{2060}\u{00A0}\u{2060}\(Text(Image(uiImage: image)).baselineOffset(-2))")
  }

  private func phrase(_ call: ToolPhrase) -> Text {
    let verb = Text(call.verb).font(.ui(.subheadline))
    guard !call.target.isEmpty else { return verb }
    return Text("\(verb) \(Text(call.target).font(.mono(.caption)))")
  }

  private func swept(_ words: Text) -> Text { words.foregroundStyle(Color.textPrimary).customAttribute(Swept()) }

  @MainActor private static var images: [String: UIImage] = [:]

  /// An SF Symbol at the size it has inside a line of text, made once per name and size.
  @MainActor private static func image(_ name: String, side: CGFloat) -> UIImage? {
    let key = "\(name)@\(side)"
    if let image = images[key] { return image }
    guard let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: side * 0.94))?
      .withRenderingMode(.alwaysTemplate) else { return nil }
    images[key] = image
    return image
  }
}

/// The words of what is still happening.
private struct Swept: TextAttribute {}

/// As the desktop's `.shimmer` (Figma 94′): the swept words at 45% outside a band that crosses them left to right in 80%
/// of a 2 s cycle, then rests out of sight. No `phase` (nothing running, or Reduce Motion): drawn plain.
private struct SweepRenderer: TextRenderer {
  let phase: Double?

  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    let runs = layout.flatMap { $0 }
    for run in runs where phase == nil || run[Swept.self] == nil { context.draw(run) }
    guard let phase else { return }
    let swept = runs.filter { $0[Swept.self] != nil }
    guard let first = swept.first else { return }
    let bounds = swept.reduce(first.typographicBounds.rect) { $0.union($1.typographicBounds.rect) }
    // The band's middle, in widths of the words: from just left of them to just right.
    let middle = -0.25 + 1.5 * min(1, phase / 0.8)
    let dim = Color.black.opacity(0.45)
    let band = Gradient(stops: [.init(color: dim, location: 0.42), .init(color: .black, location: 0.5), .init(color: dim, location: 0.58)])
    context.drawLayer { layer in
      layer.clipToLayer { mask in
        mask.fill(Path(bounds.insetBy(dx: -4, dy: -4)), with: .linearGradient(band,
          startPoint: CGPoint(x: bounds.minX + (middle - 1.25) * bounds.width, y: bounds.midY),
          endPoint: CGPoint(x: bounds.minX + (middle + 1.25) * bounds.width, y: bounds.midY)))
      }
      for run in swept { layer.draw(run) }
    }
  }
}

/// One call of an opened summary: its icon (the error mark when it failed) · verb · target.
private struct StepLine: View {
  let item: ChatItem
  @Environment(\.toolText) private var words

  var body: some View {
    let phrase = words.phrase(item)
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Group {
        if item.state == "error" {
          ToolMark(state: item.state)
        } else {
          Icon(words.icon(item.name ?? ""), size: 14).foregroundStyle(Color.textPrimary)
            .accessibilityLabel(item.state == "running" ? String(localized: "运行中") : String(localized: "完成"))
        }
      }
      // An icon has no baseline: its middle sits on the first line's.
      .alignmentGuide(.firstTextBaseline) { $0.height - 2 }
      Text(phrase.verb).font(.ui(.subheadline, medium: true)).foregroundStyle(Color.textPrimary).fixedSize()
      Text(phrase.target).font(.mono(.caption)).foregroundStyle(Color.textSecondary).frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.vertical, 6)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }
}

/// A thought in an opened summary: brain · 思考了 Ns · ›, opening its text. Without text it is only the line.
private struct ThoughtRow: View {
  let item: ChatItem
  @State private var open = false
  @Environment(\.toolText) private var words

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if item.hasThought {
        Button { open.toggle() } label: { line }
          .buttonStyle(.plain)
          .accessibilityValue(open ? String(localized: "已展开") : String(localized: "已收起"))
        if open { ThoughtText(text: item.text).padding(.leading, 22) }
      } else {
        line
      }
    }
  }

  private var line: some View {
    HStack(spacing: 8) {
      Icon(words.icon("Think"), size: 14)
      Text(words.thought(item.ms)).font(.ui(.subheadline))
      if item.hasThought { Icon(open ? "chevron.down" : "chevron.right", size: 14) }
    }
    .foregroundStyle(Color.textSecondary)
    .padding(.vertical, 6)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }
}

private struct ThoughtText: View {
  let text: String?

  var body: some View {
    if let text, !text.isEmpty { Text(text).font(.ui(.subheadline)).lineSpacing(4).foregroundStyle(Color.textSecondary) }
  }
}

/// The end of a turn that changed files: one place to see what it changed (Figma 59 Mobile/TurnSummary).
private struct TurnRow: View {
  let turn: TurnChange

  var body: some View {
    HStack(spacing: 8) {
      Icon("document", size: 16).foregroundStyle(Color.textPrimary)
      Text("这一轮改了 \(turn.files) 个文件").font(.ui(.subheadline, medium: true)).foregroundStyle(Color.textPrimary)
      Spacer(minLength: 0)
      Counts(added: turn.added, removed: turn.removed)
      Icon("chevron.right", size: 14).foregroundStyle(Color.textSecondary)
    }
    .padding(12)
    .background(Color.fillSubtle, in: RoundedRectangle(cornerRadius: Metric.radiusControl))
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }
}

/// One item of the conversation: the user's bubble, the agent's Markdown, the row of a call that stays apart (tap for
/// 45D) and system lines. Thinking and the other calls are in `StepsRow`; other kinds are filtered out in
/// `transcriptBlocks`.
struct FeedRow: View {
  let item: ChatItem
  let session: String

  var body: some View {
    switch item.kind {
    case "user":
      UserRow(item: item, session: session, meta: true)
    case "text":
      MarkdownText(text: item.text ?? "")
    case "tool":
      NavigationLink(value: Route.tool(session: session, item: item.id)) { ToolLine(item: item) }.buttonStyle(.plain)
    case "system":
      Text(item.text ?? "").font(.ui(.footnote)).foregroundStyle(Color.textSecondary).frame(maxWidth: .infinity)
    default:
      EmptyView()
    }
  }
}

/// Figma 96′A: the words of a message of yours. A long one opens folded to its first 8 lines, the last two fading, over
/// 「展开」; opened, 「收起」 at its foot folds it again. Folded only when that hides 3 lines or more (11 lines or more:
/// taller than its first 10), like the desktop (96A). Whether it is open is kept in the model while the app runs. The
/// conversation keeps its bottom still as it changes size, so the button stays where it was.
private struct UserText: View {
  let text: String
  /// Session and message id.
  let key: String
  @Environment(AppModel.self) private var model
  @State private var whole: CGFloat = 0
  @State private var firstTen: CGFloat = 0

  private func words() -> some View { Text(text).font(.ui(.callout)).lineSpacing(5).foregroundStyle(Color.textPrimary) }

  var body: some View {
    let open = model.openMessages.contains(key)
    let foldable = firstTen > 0 && whole > firstTen + 1
    let folded = foldable && !open
    VStack(alignment: .leading, spacing: 4) {
      words()
        .lineLimit(folded ? 8 : nil)
        // Eight lines: the last two are the bottom quarter.
        .mask {
          LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: folded ? 0.75 : 1), .init(color: folded ? .clear : .black, location: 1)],
                         startPoint: .top, endPoint: .bottom)
        }
        .background(alignment: .top) {
          ZStack(alignment: .top) {
            words().fixedSize(horizontal: false, vertical: true)
              .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { whole = $0 }
            words().lineLimit(10).fixedSize(horizontal: false, vertical: true)
              .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { firstTen = $0 }
          }
          .hidden()
        }
      if foldable {
        Button { model.setMessageOpen(key, !open) } label: {
          HStack(spacing: 4) {
            Text(open ? "收起" : "展开")
            Icon("chevron.down", size: 12).rotationEffect(.degrees(open ? 180 : 0))
          }
          .font(.ui(.footnote))
          .foregroundStyle(Color.textPrimary)
          .padding(.vertical, 4)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(open ? String(localized: "已展开") : String(localized: "已收起"))
      }
    }
  }
}

private struct ToolLine: View {
  let item: ChatItem
  /// Inside a fold's box: no MiniDiff.
  var compact = false

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        ToolMark(state: item.state)
        Text(item.name ?? "").font(.ui(.subheadline, medium: true)).foregroundStyle(Color.textPrimary)
        Text(item.arg ?? "").font(.mono(.caption)).foregroundStyle(Color.textSecondary).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        if let diff = item.diff { Counts(added: diff.added, removed: diff.removed) }
      }
      if item.diff == nil, let tail = lastLine(item.output) {
        Text(tail).font(.mono(.caption)).foregroundStyle(item.state == "error" ? Color.statusError : Color.textSecondary).lineLimit(1)
      }
      if !compact, let diff = item.diff, item.name != "Write", let hunk = diff.hunks.first {
        MiniDiff(lines: miniLines(hunk.lines))
      }
    }
    .padding(.vertical, 4)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }

  /// A few lines of an Edit's first hunk, from one line before its first change (a hunk opens with 3 of context).
  private func miniLines(_ lines: [String]) -> [String] {
    let first = lines.firstIndex { $0.hasPrefix("+") || $0.hasPrefix("-") } ?? 0
    let from = max(0, first - 1)
    return Array(lines[from..<min(lines.count, from + 6)])
  }
}

/// A tool call's state (Figma 59 Mobile/ToolRow): a turning arc while it runs, a check when done, ✗ in the error colour.
/// Not a session status, so done is neutral.
struct ToolMark: View {
  let state: String?

  var body: some View {
    switch state {
    case "running": Spinner(color: .textSecondary).accessibilityLabel("运行中")
    case "error": Icon("xmark", size: 14).foregroundStyle(Color.statusError).frame(width: 14, height: 14).accessibilityLabel("出错")
    default: Icon("checkmark", size: 14).foregroundStyle(Color.textSecondary).frame(width: 14, height: 14).accessibilityLabel("完成")
    }
  }
}

/// 任务清单 (Figma C1): the agent's list while it is not done, over the composer — `任务 2/5` and the item it is on; a tap
/// opens every item with its state.
struct TodoBar: View {
  let todos: [ChatTodo]
  @State private var open = false

  var body: some View {
    let summary = todoSummary(todos)
    VStack(alignment: .leading, spacing: 0) {
      if open {
        VStack(alignment: .leading, spacing: 10) {
          ForEach(Array(todos.enumerated()), id: \.offset) { _, item in
            HStack(alignment: .firstTextBaseline, spacing: 10) {
              mark(item.status)
              Text(item.text).font(.ui(.subheadline))
                .foregroundStyle(item.status == "completed" ? Color.textSecondary : Color.textPrimary)
                .strikethrough(item.status == "completed", color: Color.textHint)
            }
            .accessibilityElement(children: .combine)
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 4)
      }
      Button {
        withAnimation(.snappy) { open.toggle() }
      } label: {
        HStack(spacing: 8) {
          Text("任务 \(summary.done)/\(summary.total)").font(.ui(.subheadline, medium: true)).foregroundStyle(Color.textPrimary)
            .monospacedDigit()
          Text(summary.current).font(.ui(.subheadline)).foregroundStyle(Color.textSecondary).lineLimit(1)
          Spacer(minLength: 0)
          Image(systemName: open ? "chevron.down" : "chevron.up").font(.footnote.weight(.semibold)).foregroundStyle(Color.textHint)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 40)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(String(localized: "任务 \(summary.done)/\(summary.total)：\(summary.current)"))
    }
    .glass(20)
    .padding(.horizontal, Metric.margin)
  }

  @ViewBuilder private func mark(_ status: String) -> some View {
    switch status {
    case "completed": Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.statusDone)
    case "in_progress": Image(systemName: "circle.dotted.circle").foregroundStyle(Color.statusWorking)
    default: Image(systemName: "circle").foregroundStyle(Color.textHint)
    }
  }
}
