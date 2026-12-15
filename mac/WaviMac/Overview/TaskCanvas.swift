// The overview's 任务 page (PRD F9 「任务」 v1.249–v1.312, Figma 139P `2380:24794` / `2380:25141`): one endless canvas of
// every project's notes, dotted, with the links from a card to its children; 「动态」 top right, 贴一张 · 适应窗口 at the
// bottom, the zoom bottom right. Pan: drag empty space with Space held, the middle button, two fingers; zoom: ⌘ wheel or
// pinch. A drag on empty space draws a marquee; a card drags (the selection with it) after 3 pt. Behaviour as
// src/renderer/tasks/TaskBoard.tsx; the keys are OverviewBoard's (it holds the keyboard) and the hidden buttons here.
import AppKit
import SwiftUI
import WaviKit

struct TaskCanvas: View {
  @Bindable var model: TaskBoardModel
  let cards: [TaskCardState]
  /// The leaders the box and 派给主理人… offer.
  let leaders: [CliAgent]
  /// The search field has the keyboard: ⌘A, ⌘Z are its own.
  let filterFocused: Bool
  /// ↵, double-click, 打开: the bound session's overlay, else the card's detail.
  let open: (String) -> Void
  let enterSession: (String) -> Void
  let stopSession: (String) -> Void
  /// Starts a card's leader with the model and effort picked (nil: 默认).
  let dispatch: (TaskCard, CliAgent, LeaderOptions) -> Void
  let focusBoard: () -> Void
  /// The agents that could lead a card but are not installed (the box's 没装).
  var missing: [CliAgent] = []
  /// An agent's models, for the box's model column.
  var models: (CliAgent) async -> [GuiConfigValue] = { _ in [] }
  /// A card's model, branch and dispatcher for its detail.
  var detailInfo: (TaskCard) -> TaskDetailInfo = { _ in TaskDetailInfo() }

  @State private var probe = CanvasProbe.Box()
  @State private var wheel = MonitorBox()
  @State private var hover = CGPoint.zero
  /// A drag on empty space: the last translation (pan) or the selection before it (marquee).
  @State private var panLast: CGSize?
  @State private var marqueeBase: Set<String>?
  /// A card drag: where each dragged card started, in note coordinates.
  @State private var dragStarts: [String: TaskPos]?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static let space = "taskCanvas"

  var body: some View {
    let mode = TaskLayout.mode(model.view.zoom)
    let drawing = TaskLayout.drawing(model.view.zoom)
    let layout = model.layout(mode)
    let byId = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let placed = layout.cards.map { ($0, model.screenRect($0)) }
    let rects = Dictionary(placed.map { ($0.0.id, $0.1) }, uniquingKeysWith: { a, _ in a })
    let infos = noteInfos()
    let visible = CGRect(origin: .zero, size: model.size).insetBy(dx: -40, dy: -40)
    ZStack(alignment: .topLeading) {
      // The session column's colour under the dots (139P: white, #1E1E1E dark), as every other page of the board.
      Color(nsColor: .sessionColumn)
      backdrop(links: layout.links, rects: rects, drawing: drawing)
      ForEach(placed.filter { visible.intersects($0.1) }, id: \.0.id) { item in
        if let card = byId[item.0.id] {
          note(card, placed: item.0, rect: item.1, drawing: drawing, info: infos[card.id] ?? TaskNoteInfo())
            .transition(.asymmetric(insertion: .identity, removal: .opacity.combined(with: .scale(scale: 0.96))))
        }
      }
      // A card that goes fades out (200 ms) while the rest close the gap; pan, zoom and drags keep the same cards.
      .animation(.easeOut(duration: reduceMotion ? 0.12 : 0.2), value: cards.map(\.id))
      if let box = model.marquee {
        let rect = CGRect(
          x: min(box.from.x, box.to.x), y: min(box.from.y, box.to.y), width: abs(box.from.x - box.to.x),
          height: abs(box.from.y - box.to.y))
        Rectangle()
          .fill(Color.accentColor.opacity(0.08))
          .strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 1)
          .frame(width: rect.width, height: rect.height)
          .offset(x: rect.minX, y: rect.minY)
          .allowsHitTesting(false)
      }
      panes
      if let compose = model.compose {
        TaskComposeBox(
          model: model, state: compose, leaders: leaders, missing: missing, models: models,
          onPasted: { card, agent, picked in
            focusBoard()
            if let agent { dispatch(card, agent, picked) }
          })
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .clipped()
    .coordinateSpace(.named(Self.space))
    .background(CanvasProbe(box: probe))
    .onGeometryChange(for: CGSize.self) {
      $0.size
    } action: {
      model.size = $0
    }
    .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
      if case .active(let point) = phase { hover = point }
    }
    .background { shortcuts }
    .onAppear { watchWheel(true) }
    .onDisappear { watchWheel(false) }
  }

  // MARK: - Backdrop: dots, links, empty-space gestures

  private func backdrop(links: [TaskLink], rects: [String: CGRect], drawing: TaskDrawing) -> some View {
    let view = model.view
    let s = TaskLayout.scale(view.zoom)
    return Canvas { context, size in
      // 1.3 pt squares on a 10 pt grid at 100 %, sparser when zoomed out so they never turn into a texture.
      var pitch = 10 * s
      while pitch < 8 { pitch *= 2 }
      let dot = 1.3
      let x0 = view.x.truncatingRemainder(dividingBy: pitch) - pitch
      let y0 = view.y.truncatingRemainder(dividingBy: pitch) - pitch
      var dots = Path()
      var y = y0
      while y < size.height + pitch {
        var x = x0
        while x < size.width + pitch {
          dots.addRect(CGRect(x: x, y: y, width: dot, height: dot))
          x += pitch
        }
        y += pitch
      }
      context.fill(dots, with: .color(TaskNoteStyle.dots))
      guard drawing != .dot else { return }
      let r = drawing == .note ? 4 * s : 2.5 * s
      for link in links {
        guard let from = rects[link.fromId], let to = rects[link.toId] else { continue }
        let a = CGPoint(x: from.maxX, y: from.midY)
        let b = CGPoint(x: to.minX, y: to.midY)
        let mid = (a.x + b.x) / 2
        var path = Path()
        path.move(to: a)
        path.addCurve(to: b, control1: CGPoint(x: mid, y: a.y), control2: CGPoint(x: mid, y: b.y))
        context.stroke(path, with: .color(TaskNoteStyle.link), lineWidth: 2 * min(1, s))
        for end in [a, b] {
          context.fill(
            Path(ellipseIn: CGRect(x: end.x - r, y: end.y - r, width: 2 * r, height: 2 * r)),
            with: .color(TaskNoteStyle.link))
        }
      }
    }
    .contentShape(Rectangle())
    .gesture(
      DragGesture(minimumDistance: TaskBoardModel.dragSlop, coordinateSpace: .named(Self.space))
        .onChanged(dragSpace)
        .onEnded { _ in
          panLast = nil
          marqueeBase = nil
          model.marquee = nil
        }
    )
    .onTapGesture {
      model.selected = []
      model.detail = nil
      focusBoard()
    }
    .contextMenu {
      Button("在这里贴一张") { model.composeHere(hover) }
        .keyboardShortcut("n", modifiers: [])
      Button("全选") { model.selectAll() }
        .keyboardShortcut("a", modifiers: .command)
      Divider()
      Button("适应窗口") { model.fit() }
        .keyboardShortcut("1", modifiers: .shift)
    }
    .accessibilityLabel(Text("任务画布"))
  }

  private func dragSpace(_ value: DragGesture.Value) {
    if panLast != nil || (marqueeBase == nil && model.spacePans) {
      let last = panLast ?? .zero
      model.pan(value.translation.width - last.width, value.translation.height - last.height)
      panLast = value.translation
      return
    }
    if marqueeBase == nil {
      marqueeBase = NSEvent.modifierFlags.contains(.shift) ? model.selected : []
      focusBoard()
    }
    model.marquee = (value.startLocation, value.location)
    model.selectIn(from: value.startLocation, to: value.location, base: marqueeBase ?? [])
  }

  // MARK: - Cards

  /// Each parent's segments and progress, and how many below each card wait on the user.
  private func noteInfos() -> [String: TaskNoteInfo] {
    let states = Dictionary(cards.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
    let stateOf = { (task: TaskCard) in states[task.id] ?? .idle }
    var out: [String: TaskNoteInfo] = [:]
    func walk(_ node: TaskNode) {
      out[node.task.id] = TaskNoteInfo(
        segments: node.segments(stateOf), progress: node.progress(stateOf), waiting: node.waitingBelow(stateOf))
      node.children.forEach(walk)
    }
    TaskNode.tree(model.tasks).forEach(walk)
    return out
  }

  private func note(_ card: TaskCardState, placed: PlacedTask, rect: CGRect, drawing: TaskDrawing, info: TaskNoteInfo)
    -> some View
  {
    let id = card.id
    let dragging = dragStarts?[id] != nil
    return TaskNote(
      card: card, drawing: drawing, parent: placed.parent, info: info, size: rect.size,
      scale: TaskLayout.scale(model.view.zoom), selected: model.selected.contains(id),
      dimmed: model.matching.map { !$0.contains(id) } ?? false, dragging: dragging && !reduceMotion
    )
    .modifier(TaskNoteMotion(cue: model.cues[id], reduce: reduceMotion))
    .contentShape(.rect(cornerRadius: TaskNoteStyle.radius))
    .onTapGesture(count: 2) { open(id) }
    .simultaneousGesture(
      TapGesture().onEnded {
        model.select(id, additive: NSEvent.modifierFlags.contains(.shift))
        focusBoard()
      }
    )
    .gesture(
      DragGesture(minimumDistance: TaskBoardModel.dragSlop, coordinateSpace: .named(Self.space))
        .onChanged { value in dragCard(id, drawing: drawing, value) }
        .onEnded { _ in
          panLast = nil
          dragStarts = nil
          Task { await model.endDrag(save: true) }
        }
    )
    .contextMenu { cardMenu(card) }
    .popover(
      isPresented: Binding(
        get: { model.detail == id }, set: { if !$0, model.detail == id { model.detail = nil } }),
      arrowEdge: .trailing
    ) {
      TaskDetail(
        model: model, cardId: id, cards: cards, editsTitle: model.detailEditsTitle, info: detailInfo(card.task),
        enterSession: enterSession, stopSession: stopSession,
        redispatch: model.canRedispatch(card) && !leaders.isEmpty
          ? {
            model.detail = nil
            model.redispatch = id
          } : nil)
    }
    .popover(
      isPresented: Binding(
        get: { model.redispatch == id }, set: { if !$0, model.redispatch == id { model.redispatch = nil } }),
      arrowEdge: .bottom
    ) {
      TaskRedispatch(card: card.task, leaders: leaders) { agent in
        model.redispatch = nil
        // With the model and effort remembered for that agent, as the new-card box starts it (Redispatch.tsx).
        Task {
          let listed = LeaderPicks.models(agent, probed: await models(agent)).map(\.value)
          dispatch(card.task, agent, .remembered(agent, models: listed))
        }
      }
    }
    .frame(width: rect.width, height: rect.height)
    .position(x: rect.midX, y: rect.midY)
    .zIndex(dragging ? 2 : model.detail == id ? 1 : 0)
  }

  private func dragCard(_ id: String, drawing: TaskDrawing, _ value: DragGesture.Value) {
    // The dot drawing has no cards to take hold of; Space or the middle button pan instead.
    guard drawing != .dot else { return }
    if model.spacePans || panLast != nil {
      let last = panLast ?? .zero
      model.pan(value.translation.width - last.width, value.translation.height - last.height)
      panLast = value.translation
      return
    }
    if dragStarts == nil {
      if !model.selected.contains(id) { model.selected = [id] }
      dragStarts = model.places(model.topmost(model.selected))
      focusBoard()
    }
    let per = model.notePerPoint
    let limit = TaskPos.limit
    let clamp = { (n: Double) in max(-limit, min(limit, n)) }
    var held: [String: TaskPos] = [:]
    for (card, from) in dragStarts ?? [:] {
      held[card] = TaskPos(
        x: clamp(from.x + value.translation.width * per), y: clamp(from.y + value.translation.height * per))
    }
    model.overrides = held
  }

  @ViewBuilder
  private func cardMenu(_ card: TaskCardState) -> some View {
    let many = model.selected.count > 1 && model.selected.contains(card.id)
    if many {
      let ids = Array(model.selected)
      let live = ids.filter { id in model.tasks.first { $0.id == id }?.manual != .canceled }
      if !live.isEmpty {
        Button("取消 \(live.count) 个任务") { Task { await model.setManual(live, .canceled) } }
      }
      let placedByHand = ids.filter { id in model.tasks.first { $0.id == id }?.pos != nil }
      if !placedByHand.isEmpty {
        Button("恢复自动排") { Task { await model.resetPlaces(placedByHand) } }
      }
      Divider()
      Button("删除 \(ids.count) 张", role: .destructive) { Task { await model.remove(ids) } }
    } else {
      let id = card.id
      Button("打开") { open(id) }
      if model.canRedispatch(card) && !leaders.isEmpty {
        Button("派给主理人…") {
          model.selected = [id]
          model.redispatch = id
        }
      }
      Button("编辑") {
        model.detailEditsTitle = true
        model.detail = id
      }
      if model.canAddChild(id) {
        Button("加子任务") { model.addChild(id) }
      }
      Divider()
      if card.task.pos != nil {
        Button("恢复自动排") { Task { await model.resetPlaces([id]) } }
      }
      let canceled = card.task.manual == .canceled
      Button {
        Task { await model.setManual([id], canceled ? .todo : .canceled) }
      } label: {
        canceled ? Text("恢复任务") : Text("取消任务")
      }
      Divider()
      Button("删除", role: .destructive) { Task { await model.remove([id]) } }
    }
  }

  // MARK: - Panes (Figma 139P: 动态, toolbar, zoom)

  private var panes: some View {
    ZStack {
      if !model.events.isEmpty {
        TaskActivityPane(model: model)
          .padding(16)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
      }
      VStack(spacing: 8) {
        if let text = model.undoText {
          HStack(spacing: 8) {
            Text(verbatim: text)
            Button("撤销") { Task { await model.undo() } }
              .buttonStyle(.link)
            Text(verbatim: "⌘Z").foregroundStyle(.tertiary)
          }
          .font(.system(size: 13))
          .padding(.horizontal, 12)
          .frame(height: 32)
          .background(.bar, in: .rect(cornerRadius: 10))
          .accessibilityElement(children: .combine)
        }
        if let problem = model.problem {
          Text(verbatim: problem)
            .font(.system(size: 13))
            .foregroundStyle(Color(nsColor: .systemRed))
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(.bar, in: .rect(cornerRadius: 10))
        }
        TaskToolbar(model: model)
      }
      .padding(.bottom, 16)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
      TaskZoomControl(model: model)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }
  }

  // MARK: - Keys the window would take first (⌘Z ⌘A ⌘E ⌥D)

  private var shortcuts: some View {
    let off = filterFocused || model.compose != nil || model.detail != nil
    return Group {
      Button("") { Task { await model.undo() } }.keyboardShortcut("z", modifiers: .command)
      Button("") { model.selectAll() }.keyboardShortcut("a", modifiers: .command)
      Button("") {
        guard model.selected.count == 1, let id = model.selected.first else { return }
        model.detailEditsTitle = true
        model.detail = id
      }
      .keyboardShortcut("e", modifiers: .command)
      Button("") { model.toggleActivity() }.keyboardShortcut("d", modifiers: .option)
    }
    .opacity(0)
    .accessibilityHidden(true)
    .disabled(off)
  }

  // MARK: - Wheel and pinch (TaskBoard.tsx onWheel)

  /// Two-finger scroll pans; ⌘ scroll and pinch zoom around the pointer. A local monitor, since SwiftUI has no wheel
  /// gesture on macOS; it takes only the events over the canvas.
  private func watchWheel(_ on: Bool) {
    if let monitor = wheel.monitor {
      NSEvent.removeMonitor(monitor)
      wheel.monitor = nil
    }
    guard on else { return }
    let model = model
    let probe = probe
    wheel.monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { event in
      let taken = MainActor.assumeIsolated {
        guard let local = probe.local(event), !model.blocksCanvas else { return false }
        if event.type == .magnify {
          model.zoom(to: model.view.zoom * (1 + event.magnification), around: local)
          return true
        }
        let k: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        if event.modifierFlags.contains(.command) {
          model.zoom(to: model.view.zoom * exp(event.scrollingDeltaY * k * 0.005), around: local)
        } else {
          let horizontal = event.modifierFlags.contains(.shift) && event.scrollingDeltaX == 0
          model.pan(
            (horizontal ? event.scrollingDeltaY : event.scrollingDeltaX) * k,
            horizontal ? 0 : event.scrollingDeltaY * k)
        }
        return true
      }
      return taken ? nil : event
    }
  }
}

extension TaskBoardModel {
  /// A box or popover over the canvas keeps the wheel and the keys.
  var blocksCanvas: Bool { compose != nil || detail != nil || redispatch != nil }
}

/// A view behind the canvas that says where a window event falls on it (top-left origin), or nil off it.
struct CanvasProbe: NSViewRepresentable {
  @MainActor
  final class Box {
    weak var view: NSView?

    func local(_ event: NSEvent) -> CGPoint? {
      guard let view, event.window === view.window else { return nil }
      let point = view.convert(event.locationInWindow, from: nil)
      return view.bounds.contains(point) ? point : nil
    }
  }

  final class Probe: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  let box: Box

  func makeNSView(context: Context) -> Probe {
    let view = Probe()
    box.view = view
    return view
  }

  func updateNSView(_ view: Probe, context: Context) { box.view = view }
}

// MARK: - Panes

/// 「动态」 (Panes.tsx ActivityPanel): what happened on the board, newest first; ⌥D folds it.
struct TaskActivityPane: View {
  let model: TaskBoardModel
  static let shown = 6

  var body: some View {
    let open = model.activityOpen
    VStack(alignment: .leading, spacing: 8) {
      Button {
        model.toggleActivity()
      } label: {
        HStack {
          Text("动态").font(.system(size: 13, weight: .medium))
          Spacer()
          Text(verbatim: "⌥D").font(.system(size: 12)).foregroundStyle(.tertiary)
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .help(open ? Text("收起动态") : Text("展开动态"))
      if open {
        ForEach(model.events.prefix(Self.shown), id: \.id) { event in
          HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: Self.clock(event.at))
              .font(.system(size: 11).monospacedDigit())
              .foregroundStyle(.tertiary)
            Text(verbatim: Self.text(event))
              .font(.system(size: 12))
              .foregroundStyle(.secondary)
              .lineLimit(2)
          }
          .accessibilityElement(children: .combine)
        }
      }
    }
    .padding(.top, 12)
    .padding([.horizontal, .bottom], 16)
    .padding(.bottom, open ? 0 : -4)
    .frame(width: 260, alignment: .leading)
    .background {
      let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
      shape.fill(Color(nsColor: .dynamic(light: .white, dark: TaskNoteStyle.rgb(0x262628))))
        .overlay(shape.strokeBorder(TaskNoteStyle.border, lineWidth: 1))
        .shadow(color: TaskNoteStyle.pinShadow, radius: 6, y: 4)
    }
  }

  static func clock(_ at: Double) -> String {
    Date(timeIntervalSince1970: at / 1000).formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
  }

  static func text(_ e: TaskActivity.Event) -> String {
    let seq = Int(e.seq)
    switch e.kind {
    case .added: return String(ui: "#\(seq) \(e.title) 贴出")
    case .started: return String(ui: "#\(seq) \(e.title) 开始")
    case .dispatched: return String(ui: "#\(seq) \(e.title) 已派发")
    case .done: return String(ui: "#\(seq) \(e.title) 完成")
    case .attention: return String(ui: "#\(seq) \(e.title) 等你处理")
    case .error: return String(ui: "#\(seq) \(e.title) 出错")
    case .canceled: return String(ui: "#\(seq) \(e.title) 已取消")
    case .split:
      let parent = Int(e.parentSeq ?? 0)
      if let to = e.toSeq { return String(ui: "#\(parent) 拆出 #\(seq) – #\(Int(to))") }
      return String(ui: "#\(parent) 拆出 #\(seq)")
    case .notDispatched:
      let lang: Lang = AppLang.lang
      return String(ui: "#\(seq) 没有派发：\((e.reason ?? .failed).reason(lang))")
    }
  }
}

/// 贴一张 N · 适应窗口 ⇧1 (Panes.tsx Toolbar).
private struct TaskToolbar: View {
  let model: TaskBoardModel

  var body: some View {
    HStack(spacing: 4) {
      Button {
        model.startCompose()
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "plus")
          Text("贴一张")
          Text(verbatim: "N").font(.system(size: 12)).foregroundStyle(.tertiary)
        }
      }
      Divider().frame(height: 16)
      Button {
        model.fit()
      } label: {
        HStack(spacing: 6) {
          Text("适应窗口")
          Text(verbatim: "⇧1").font(.system(size: 12)).foregroundStyle(.tertiary)
        }
      }
    }
    .buttonStyle(TaskPaneButtonStyle())
    .font(.system(size: 13))
    .padding(4)
    .background(paneBackground)
  }
}

/// − 100 % + (Panes.tsx ZoomControl).
private struct TaskZoomControl: View {
  let model: TaskBoardModel

  var body: some View {
    HStack(spacing: 0) {
      Button {
        model.zoom(step: -1)
      } label: {
        Image(systemName: "minus")
      }
      .help(Text("缩小"))
      .accessibilityLabel(Text("缩小"))
      Text(verbatim: "\(Int((model.view.zoom * 100).rounded()))%")
        .font(.system(size: 13).monospacedDigit())
        .foregroundStyle(.secondary)
        .frame(minWidth: 44)
        .accessibilityLabel(Text("缩放"))
      Button {
        model.zoom(step: 1)
      } label: {
        Image(systemName: "plus")
      }
      .help(Text("放大"))
      .accessibilityLabel(Text("放大"))
    }
    .buttonStyle(TaskPaneButtonStyle())
    .padding(4)
    .background(paneBackground)
  }
}

private var paneBackground: some View {
  let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
  return shape.fill(Color(nsColor: .dynamic(light: .white, dark: TaskNoteStyle.rgb(0x262628))))
    .overlay(shape.strokeBorder(TaskNoteStyle.border, lineWidth: 1))
    .shadow(color: TaskNoteStyle.shadow, radius: 4, y: 2)
}

/// 28 high, 10 in, the system's hover fill.
private struct TaskPaneButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    Hovering(configuration: configuration)
  }

  private struct Hovering: View {
    let configuration: ButtonStyleConfiguration
    @State private var hovered = false

    var body: some View {
      configuration.label
        .padding(.horizontal, 10)
        .frame(minHeight: 28)
        .background(
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(
              configuration.isPressed
                ? Color(nsColor: .systemFill) : hovered ? Color(nsColor: .quaternarySystemFill) : .clear)
        )
        .contentShape(.rect(cornerRadius: 8))
        .onHover { hovered = $0 }
    }
  }
}
