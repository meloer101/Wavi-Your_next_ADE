// 会话浮层 (PRD F9 进度 · 会话浮层, v1.312 for 任务 cards, Figma 142H; overview/SessionOverlay.tsx): up to four sessions
// over the board, each its full interactive terminal (or a GUI session's chat) in a tile of its own, the scrim over
// the whole window, sidebar included. Centred at `min(window − 96, 1600)` × `min(window − 64, 1040)` until an edge is
// dragged: each edge and corner moves on its own within the window (double-click restores the default). A tile's bar
// drags it onto another (the middle swaps them, an edge puts it beside that one); the gaps between tiles drag to
// resize them. The bar: status glyph · title · project › branch · the conflict radar's mark | status and time · 进入会话
// · (the top-right tile) 并排, which adds a picker tile · 关闭, which closes the tile and with the last one the overlay.
// Esc (outside a terminal, which keeps every key) and a click on the scrim close the overlay; ⏎ outside a terminal
// enters the first session.
import SwiftUI
import WaviKit

struct SessionOverlay: View {
  @Bindable var model: OverviewModel
  /// The board's sessions, in board order: the picker offers the ones not shown.
  let board: [String]
  let enter: (String) -> Void
  @Environment(WorkspaceStore.self) private var store
  @Environment(StatusStore.self) private var status
  @Environment(WorktreeServices.self) private var services
  /// A bar being dragged: the tile, and where it would land.
  @State private var drag: (id: String, target: (id: String, zone: DropZone)?)?
  /// The layout and the overlay's rect when a gap or an edge started to move.
  @State private var resizeBase: OverlayLayout?
  @State private var edgeBase: SplitRect?

  /// The space between tiles, which is also where they resize (--space-12).
  static let gap: CGFloat = 12
  private static let space = "overlayPanel"

  var body: some View {
    GeometryReader { geo in
      let viewport = SplitSize(width: geo.size.width, height: geo.size.height)
      let rect = model.overlayRect.map { OverlayLayout.fit($0, viewport: viewport) } ?? Self.defaultRect(viewport)
      ZStack(alignment: .topLeading) {
        Color.black.opacity(0.32)
          .contentShape(.rect)
          .onTapGesture(perform: close)
          .accessibilityAddTraits(.isButton)
          .accessibilityLabel(Text("关闭"))
        if let layout = model.layout {
          panel(layout, size: CGSize(width: rect.width, height: rect.height), viewport: viewport, rect: rect)
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.x, y: rect.y)
        }
      }
      .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
    }
    .ignoresSafeArea()
    .onExitCommand(perform: close)
    #if DEBUG
      .onAppear { SessionOverlay.shown = model.overlay }
      .onChange(of: model.layout) { SessionOverlay.shown = model.overlay }
      .onDisappear { SessionOverlay.shown = nil }
    #endif
  }

  static func defaultRect(_ viewport: SplitSize) -> SplitRect {
    let width = max(480, min(viewport.width - 96, 1600))
    let height = max(320, min(viewport.height - 64, 1040))
    return SplitRect(x: (viewport.width - width) / 2, y: (viewport.height - height) / 2, width: width, height: height)
  }

  private func close() { model.overlay = nil }

  private func panel(_ layout: OverlayLayout, size: CGSize, viewport: SplitSize, rect: SplitRect) -> some View {
    let inner = CGSize(width: size.width - 2 * Self.gap, height: size.height - 2 * Self.gap)
    let measured = layout.measure(width: inner.width, height: inner.height, gap: Self.gap)
    let ids = layout.ids
    let canAdd = !model.picking && layout.canAdd
    return ZStack(alignment: .topLeading) {
      ForEach(measured.tiles, id: \.id) { tile in
        Group {
          if tile.id == OverlayLayout.pickerSlot {
            OverlayPicker(rows: board.filter { !ids.contains($0) }) {
              model.addPane($0)
            } cancel: {
              model.setPicking(false)
            }
          } else {
            tileView(
              tile.id, movable: ids.count > 1, add: canAdd && layout.corner == tile.id, tiles: measured.tiles,
              last: ids.count == 1)
          }
        }
        .frame(width: tile.rect.width, height: tile.rect.height)
        .offset(x: tile.rect.x, y: tile.rect.y)
        .opacity(drag?.id == tile.id ? 0.6 : 1)
      }
      ForEach(Array(measured.handles.enumerated()), id: \.offset) { _, handle in
        gapHandle(handle, layout: layout, inner: inner)
      }
      if let target = drag?.target, let tile = measured.tiles.first(where: { $0.id == target.id }) {
        let box = SplitNode.dropRect(tile.rect, target.zone)
        RoundedRectangle(cornerRadius: 10)
          .fill(Color.accentColor.opacity(0.15))
          .strokeBorder(Color.accentColor, lineWidth: 2)
          .frame(width: box.width, height: box.height)
          .offset(x: box.x, y: box.y)
          .allowsHitTesting(false)
      }
    }
    .frame(width: inner.width, height: inner.height, alignment: .topLeading)
    .coordinateSpace(.named(Self.space))
    .padding(Self.gap)
    .background(Color(nsColor: .sessionColumn), in: .rect(cornerRadius: 16))
    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
    .shadow(color: .black.opacity(0.3), radius: 24, y: 12)
    .overlay { edges(rect: rect, viewport: viewport) }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(verbatim: ids.map(title).joined(separator: " · ")))
    .onKeyPress(.return) {
      guard let first = ids.first else { return .ignored }
      enter(first)
      return .handled
    }
  }

  // MARK: - A tile

  private func title(_ id: String) -> String {
    store.isPreview ? store.shell.row(id)?.title ?? id : store.session(id)?.title ?? ""
  }

  /// `项目 › 分支`, the branch left out for the main checkout's empty one.
  private func place(_ id: String) -> String {
    if store.isPreview { return store.shell.group(of: id)?.name ?? "" }
    let project = store.project(of: id)?.name ?? ""
    guard let branch = store.worktree(of: id)?.branch, !branch.isEmpty else { return project }
    return "\(project) › \(branch)"
  }

  private func agent(_ id: String) -> AgentMarkKind {
    store.isPreview
      ? store.shell.row(id)?.agent ?? .claude
      : store.session(id).map { AgentMarkKind($0.kind) } ?? .claude
  }

  private func glyph(_ id: String) -> SessionStatus {
    store.isPreview ? store.shell.row(id)?.status ?? status.live(id).glyph : status.live(id).glyph
  }

  /// The conflict radar's mark for the session's worktree (`useSessionRadarMark`).
  private func radar(_ id: String) -> RadarMark? {
    guard let root = store.project(of: id)?.rootPath, let path = store.worktree(of: id)?.path else { return nil }
    return services.radarMark(root: root, worktree: path)
  }

  private func tileView(_ id: String, movable: Bool, add: Bool, tiles: [PaneBox], last: Bool) -> some View {
    let live = status.live(id)
    let glyph = glyph(id)
    return VStack(spacing: 0) {
      HStack(spacing: 8) {
        StatusGlyph(status: glyph)
        Text(verbatim: title(id)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
        Text(verbatim: place(id)).font(.system(size: 12)).foregroundStyle(.tertiary).lineLimit(1)
        if let mark = radar(id) { RadarTagView(mark: mark, short: false) }
        Spacer(minLength: 12)
        HStack(spacing: 4) {
          Text(verbatim: glyph.overlayWord(told: live.told))
          if let since = live.since {
            Text(verbatim: "·")
            ElapsedText(since: since)
          }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize()
        Divider().frame(height: 14)
        if add {
          Button {
            model.setPicking(true)
          } label: {
            Label("并排", systemImage: "rectangle.split.2x1").labelStyle(.titleAndIcon)
          }
          .buttonStyle(.stateText)
          .font(.system(size: 12))
          .help(Text("并排添加会话"))
        }
        Button {
          enter(id)
        } label: {
          Image(systemName: "arrow.up.right.square")
        }
        .buttonStyle(.stateIcon)
        .help(Text("进入会话"))
        .accessibilityLabel(Text("进入会话"))
        Button {
          if last { close() } else { model.closePane(id) }
        } label: {
          Image(systemName: "xmark")
        }
        .buttonStyle(.stateIcon)
        .help(Text("关闭"))
        .accessibilityLabel(Text("关闭"))
      }
      .padding(.horizontal, 12)
      .frame(height: 40)
      .contentShape(.rect)
      .gesture(barDrag(id, tiles: tiles), including: movable ? .all : .subviews)
      content(id)
    }
    .background(Color(nsColor: .sessionColumn))
    .clipShape(.rect(cornerRadius: 10))
    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(verbatim: title(id)))
  }

  @ViewBuilder
  private func content(_ id: String) -> some View {
    if store.isCLI(id) {
      if let request = store.spawnRequest(id) {
        TerminalPane(session: id, request: request, takesFocus: false)
      } else {
        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
          .task(id: id) { await store.prepare(id) }
      }
    } else if store.isPreview || store.session(id) != nil {
      SessionDetail(sessionID: id, agent: agent(id), inspectorOpen: false)
    } else {
      Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  // MARK: - Dragging

  /// A bar dragged 4 points or more: the tile under the pointer (never the dragged one or the picker) and its zone.
  private func barDrag(_ id: String, tiles: [PaneBox]) -> some Gesture {
    DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
      .onChanged { value in
        let p = value.location
        let tile = tiles.first {
          $0.id != id && $0.id != OverlayLayout.pickerSlot && p.x >= $0.rect.x && p.x < $0.rect.x + $0.rect.width
            && p.y >= $0.rect.y && p.y < $0.rect.y + $0.rect.height
        }
        drag = (
          id,
          tile.map {
            ($0.id, SplitNode.dropZone((p.x - $0.rect.x) / $0.rect.width, (p.y - $0.rect.y) / $0.rect.height))
          }
        )
      }
      .onEnded { _ in
        if let target = drag?.target, let layout = model.layout {
          model.layout = layout.moving(id, onto: target.id, zone: target.zone)
        }
        drag = nil
      }
  }

  /// A gap between columns or tiles: dragging it moves that boundary, as a share of the span.
  private func gapHandle(_ handle: OverlayLayout.Handle, layout: OverlayLayout, inner: CGSize) -> some View {
    let vertical = handle.column == nil
    return Color.clear
      .contentShape(.rect)
      .frame(width: handle.rect.width, height: handle.rect.height)
      .offset(x: handle.rect.x, y: handle.rect.y)
      .pointerStyle(vertical ? .columnResize : .rowResize)
      .gesture(
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
          .onChanged { value in
            let base = resizeBase ?? layout
            if resizeBase == nil { resizeBase = layout }
            if let column = handle.column {
              let count = base.columns.indices.contains(column) ? base.columns[column].ids.count : 1
              let span = inner.height - Self.gap * CGFloat(count - 1)
              guard span > 0 else { return }
              model.layout = base.resizingRows(column: column, handle.index, by: value.translation.height / span)
            } else {
              let span = inner.width - Self.gap * CGFloat(base.columns.count - 1)
              guard span > 0 else { return }
              model.layout = base.resizingColumns(handle.index, by: value.translation.width / span)
            }
          }
          .onEnded { _ in resizeBase = nil }
      )
      .accessibilityLabel(Text(vertical ? "调整宽度" : "调整高度"))
  }

  /// The overlay's edges and corners: each drags on its own, within the window; a double click restores the default.
  private func edges(rect: SplitRect, viewport: SplitSize) -> some View {
    let thick: CGFloat = 6
    let parts: [(OverlayLayout.Edge, Alignment, CGSize?)] = [
      (.n, .top, CGSize(width: .infinity, height: thick)), (.s, .bottom, CGSize(width: .infinity, height: thick)),
      (.e, .trailing, CGSize(width: thick, height: .infinity)), (.w, .leading, CGSize(width: thick, height: .infinity)),
      ([.n, .e], .topTrailing, nil), ([.n, .w], .topLeading, nil), ([.s, .e], .bottomTrailing, nil),
      ([.s, .w], .bottomLeading, nil),
    ]
    return ZStack {
      ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
        let (edge, alignment, size) = part
        Color.clear
          .contentShape(.rect)
          .frame(
            maxWidth: size.map { $0.width == .infinity ? .infinity : $0.width } ?? 14,
            maxHeight: size.map { $0.height == .infinity ? .infinity : $0.height } ?? 14
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
          .pointerStyle(.frameResize(position: Self.position(edge)))
          .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
              .onChanged { value in
                let start = edgeBase ?? rect
                if edgeBase == nil { edgeBase = rect }
                model.overlayRect = OverlayLayout.resize(
                  start, edge: edge, dx: value.translation.width, dy: value.translation.height, viewport: viewport)
              }
              .onEnded { _ in edgeBase = nil }
          )
          .simultaneousGesture(TapGesture(count: 2).onEnded { model.overlayRect = nil })
          .help(Text("拖动调整大小，双击恢复默认"))
          .accessibilityHidden(true)
      }
    }
    .padding(-3)
  }

  private static func position(_ edge: OverlayLayout.Edge) -> FrameResizePosition {
    switch edge {
    case [.n, .e]: .topTrailing
    case [.n, .w]: .topLeading
    case [.s, .e]: .bottomTrailing
    case [.s, .w]: .bottomLeading
    case .n: .top
    case .s: .bottom
    case .e: .trailing
    default: .leading
    }
  }
}

/// The tile that picks the next session to show: every other session on the board, in board order.
private struct OverlayPicker: View {
  let rows: [String]
  let pick: (String) -> Void
  let cancel: () -> Void
  @Environment(WorkspaceStore.self) private var store
  @Environment(StatusStore.self) private var status

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("添加会话").font(.system(size: 13, weight: .semibold))
        Spacer()
        Button(action: cancel) { Image(systemName: "xmark") }
          .buttonStyle(.stateIcon)
          .help(Text("取消"))
          .accessibilityLabel(Text("取消"))
      }
      .padding(.horizontal, 12)
      .frame(height: 40)
      if rows.isEmpty {
        Text("看板上没有其他会话了。")
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          VStack(spacing: 2) {
            ForEach(rows, id: \.self) { id in
              Button {
                pick(id)
              } label: {
                HStack(spacing: 8) {
                  StatusGlyph(status: status.live(id).glyph)
                  Text(verbatim: title(id)).font(.system(size: 13)).lineLimit(1)
                  Spacer(minLength: 8)
                  Text(verbatim: status.live(id).glyph.overlayWord(told: status.live(id).told))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .contentShape(.rect)
              }
              .buttonStyle(.stateRow(radius: 8))
            }
          }
          .padding(6)
        }
      }
    }
    .background(Color(nsColor: .sessionColumn))
    .clipShape(.rect(cornerRadius: 10))
    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text("添加会话"))
  }

  private func title(_ id: String) -> String {
    store.isPreview ? store.shell.row(id)?.title ?? id : store.session(id)?.title ?? ""
  }
}

#if DEBUG
  extension SessionOverlay {
    /// The first session the overlay shows, for the checks.
    @MainActor static var shown: String?
  }
#endif

extension SessionStatus {
  /// The status word of an overlay tile's bar and the picker's rows: 等你回答 while the session's leader's `wavi tell`
  /// waits on the user (overview/model.ts `toldNow`), else the glyph's own word.
  func overlayWord(told: Bool) -> String {
    told && self == .waiting ? String(ui: "overview.told", defaultValue: "等你回答") : word
  }
}
