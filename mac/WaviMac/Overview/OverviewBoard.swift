// The overview (Figma 138G): one column per status, 等你处理 first, each session a tile. The toolbar carries the
// 进度 / GitHub / 任务 segmented control and the filter field.
import SwiftUI

enum OverviewPage: String, CaseIterable, Identifiable {
  case progress
  case github
  case tasks

  var id: Self { self }

  var title: LocalizedStringKey {
    switch self {
    case .progress: "进度"
    case .github: "GitHub"
    case .tasks: "任务"
    }
  }
}

struct OverviewBoard: View {
  let tiles: [BoardTileState]
  @State private var page = OverviewPage.progress
  @State private var filter = ""

  var body: some View {
    ScrollView {
      HStack(alignment: .top, spacing: 14) {
        ForEach(SessionStatus.allCases, id: \.self) { status in
          BoardColumn(status: status, tiles: tiles.filter { $0.status == status })
        }
      }
      .padding(.horizontal, 16)
      .padding(.top, 12)
    }
    .toolbar {
      ToolbarItem(placement: .navigation) {
        Picker(selection: $page) {
          ForEach(OverviewPage.allCases) { page in
            Text(page.title).tag(page)
          }
        } label: {
          EmptyView()
        }
        .pickerStyle(.segmented)
      }
      ToolbarSpacer(.flexible)
    }
    .searchable(text: $filter, placement: .toolbar, prompt: Text("过滤 p:项目 s:状态"))
  }
}

private struct BoardColumn: View {
  let status: SessionStatus
  let tiles: [BoardTileState]

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        StatusGlyph(status: status)
        Text(status.title)
        Text(verbatim: "\(tiles.count)").foregroundStyle(.tertiary)
      }
      .font(.system(size: 13, weight: .bold))
      .padding(.horizontal, 4)
      .padding(.vertical, 6)
      ForEach(tiles) { tile in
        BoardTile(tile: tile)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct BoardTile: View {
  let tile: BoardTileState

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        AgentMark(agent: tile.agent)
        Text(verbatim: tile.title)
          .font(.system(size: 11, weight: .semibold))
          .lineLimit(1)
      }
      Text(verbatim: tile.action)
        .foregroundStyle(
          tile.status == .waiting ? AnyShapeStyle(SessionStatus.waiting.tint) : AnyShapeStyle(.secondary))
      Text(verbatim: tile.meta)
        .foregroundStyle(.tertiary)
    }
    .font(.system(size: 10))
    .lineLimit(1)
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.fill.quinary, in: .rect(cornerRadius: 12))
  }
}
