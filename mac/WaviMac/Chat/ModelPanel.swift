// The model picker's popover (PRD F23 v1.362): the model families as tiles, each with its version number large, the one
// in use inverted with ✓; the versions of the family in use as a row under them. Before anything is said, the agents
// above as a strip of marks (the ones that cannot run here dimmed after a rule), the tiles those of the agent chosen in
// it. Past six families a search field and three columns of smaller tiles.
import AppKit
import SwiftUI
import WaviKit

/// What the model picker lists and does, apart from drawing it (the checks read it too).
@MainActor
enum ModelPick {
  /// The agents the strip lists: before anything is said and with another agent to run (`switchesAgent`), every agent
  /// in `agentChoices`' order (ready ones first); else none.
  static func agents(_ session: ChatSession) -> [AgentChoice] {
    session.switchesAgent ? session.agentChoices : []
  }

  /// Why an agent of the strip cannot be picked, for its tooltip; nil for a ready one.
  static func note(_ choice: AgentChoice) -> String? {
    switch choice.use {
    case .ready: nil
    case .needsAdapter(let binary): String(ui: "装 \(binary) 后可用")
    case .notInstalled: String(ui: "没装")
    }
  }

  /// The tiles of `choice` (nil or the session's own agent: the session's models and pick). Another agent with no
  /// models known yet shows one 默认 tile: the agent with what it last ran with.
  static func tiles(_ session: ChatSession, _ choice: AgentChoice?, query: String = "") -> [ModelTile] {
    var (models, picked) = models(session, choice)
    if models.isEmpty, let choice, !choice.current {
      (models, picked) = ([PickOption(value: "", label: String(ui: "默认"))], nil)
    }
    return GuiFeed.modelTiles(GuiFeed.modelFamilies(models.map { ($0.value, $0.label) }), picked: picked, query: query)
  }

  /// A model picked: the session's own agent takes it; another agent's switches the session to that agent (the 默认
  /// tile, value "": with what it last ran with).
  static func choose(_ session: ChatSession, _ choice: AgentChoice?, _ value: String) {
    if let choice, !choice.current {
      session.switchAgent(choice.agent, model: value.isEmpty ? nil : value)
    } else if !value.isEmpty {
      session.choose(model: value)
    }
  }

  private static func models(_ session: ChatSession, _ choice: AgentChoice?) -> ([PickOption], String?) {
    guard let choice, !choice.current else { return (session.models, session.picks.model) }
    return (choice.models, choice.picked)
  }
}

struct ModelPanel: View {
  let session: ChatSession
  /// The agent chosen in the strip; nil: the session's own.
  @State private var viewing: CliAgent?
  /// Models asked of an agent no session has listed yet, as it is chosen in the strip.
  @State private var asked: [CliAgent: [PickOption]] = [:]
  @State private var query = ""
  @FocusState private var searching: Bool

  var body: some View {
    let agents = ModelPick.agents(session)
    let choice = choice(agents)
    let all = ModelPick.tiles(session, choice)
    let many = all.count > GuiFeed.modelTilesBeforeSearch
    let tiles = many ? ModelPick.tiles(session, choice, query: query) : all
    let picked = all.first(where: \.picked)
    VStack(alignment: .leading, spacing: 8) {
      if !agents.isEmpty {
        AgentStrip(agents: agents, viewing: choice?.agent) { pick($0) }
        Divider().padding(.horizontal, 4)
        if let choice {
          Text(verbatim: choice.agent.spec.label)
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 4)
        }
      }
      if many {
        SearchField(text: $query).focused($searching)
        ScrollView {
          grid(tiles, columns: 3, choice: choice)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 214)
        .fixedSize(horizontal: false, vertical: true)
      } else {
        grid(tiles, columns: 2, choice: choice)
      }
      // Also for a family of one version: the panel keeps its height as the pick moves between families.
      if let picked {
        VersionRow(versions: picked.family.versions, picked: picked.shown.value) {
          ModelPick.choose(session, choice, $0)
        }
      }
    }
    .padding(8)
    .frame(width: many ? 396 : 316)
    .onAppear { if many { searching = true } }
    .task(id: choice?.agent) { await ask(choice) }
  }

  private func grid(_ tiles: [ModelTile], columns: Int, choice: AgentChoice?) -> some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
      ForEach(tiles, id: \.family.key) { tile in
        ModelTileView(tile: tile, compact: columns > 2) {
          ModelPick.choose(session, choice, tile.shown.value)
        }
      }
    }
  }

  /// The agent the tiles are of, with the models asked of it once chosen in the strip.
  private func choice(_ agents: [AgentChoice]) -> AgentChoice? {
    guard !agents.isEmpty else { return nil }
    var choice = agents.first { $0.agent == viewing } ?? agents.first(where: \.current)
    if let found = choice.flatMap({ asked[$0.agent] }), choice?.models.isEmpty == true { choice?.models = found }
    return choice
  }

  private func pick(_ agent: CliAgent) {
    viewing = agent
    query = ""
  }

  /// An agent with no models known yet is asked once; its tiles fill in when it answers (its 默认 tile until then).
  private func ask(_ choice: AgentChoice?) async {
    guard let choice, !choice.current, choice.models.isEmpty, asked[choice.agent] == nil else { return }
    asked[choice.agent] = []
    let found = await session.models(of: choice.agent)
    if !found.isEmpty { asked[choice.agent] = found }
  }
}

/// The agents before anything is said: ready ones as marks, the selected one on a filled square; after a rule the ones
/// that cannot run here, dimmed, their reason in the tooltip.
private struct AgentStrip: View {
  let agents: [AgentChoice]
  let viewing: CliAgent?
  let pick: (CliAgent) -> Void

  private let columns = [GridItem(.adaptive(minimum: 32, maximum: 32), spacing: 2)]

  var body: some View {
    let ready = agents.filter { $0.use == .ready }
    let off = agents.filter { $0.use != .ready }
    VStack(alignment: .leading, spacing: 6) {
      LazyVGrid(columns: columns, alignment: .leading, spacing: 2) {
        ForEach(ready) { choice in
          Button {
            pick(choice.agent)
          } label: {
            mark(choice)
              .background(
                choice.agent == viewing ? AnyShapeStyle(.primary.opacity(0.12)) : AnyShapeStyle(.clear),
                in: .rect(cornerRadius: 9))
          }
          .buttonStyle(.stateIcon)
          .help(Text(verbatim: choice.agent.spec.label))
          .accessibilityLabel(Text(verbatim: choice.agent.spec.label))
          .accessibilityAddTraits(choice.agent == viewing ? .isSelected : [])
        }
      }
      if !off.isEmpty {
        Divider().padding(.horizontal, 4)
        LazyVGrid(columns: columns, alignment: .leading, spacing: 2) {
          ForEach(off) { choice in
            mark(choice)
              .opacity(0.3)
              .help(Text(verbatim: "\(choice.agent.spec.label) · \(ModelPick.note(choice) ?? "")"))
              .accessibilityElement()
              .accessibilityLabel(Text(verbatim: "\(choice.agent.spec.label)，\(ModelPick.note(choice) ?? "")"))
          }
        }
      }
    }
    .padding(2)
  }

  private func mark(_ choice: AgentChoice) -> some View {
    AgentMark(agent: AgentMarkKind(.agent(choice.agent)), size: 18)
      .frame(width: 32, height: 32)
      .contentShape(.rect(cornerRadius: 9))
  }
}

/// A family: its name, ✓ when it holds the model in use, the version number large; inverted when it is the one in use.
private struct ModelTileView: View {
  let tile: ModelTile
  let compact: Bool
  let action: () -> Void
  @State private var hovered = false
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 4) {
          Text(verbatim: tile.family.name)
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
          Spacer(minLength: 0)
          if tile.picked {
            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
          }
        }
        Spacer(minLength: 0)
        Text(verbatim: tile.shown.version.isEmpty ? "" : GuiFeed.modelNumber(tile.shown))
          .font(.system(size: compact ? 24 : 34, weight: .light))
          .monospacedDigit()
          .tracking(-0.6)
          .lineLimit(1)
      }
      .padding(EdgeInsets(top: 9, leading: 11, bottom: 8, trailing: 11))
      .frame(maxWidth: .infinity, alignment: .leading)
      .frame(height: compact ? 66 : 86)
      .foregroundStyle(tile.picked ? AnyShapeStyle(Color(nsColor: .textBackgroundColor)) : AnyShapeStyle(.primary))
      .background(fill, in: .rect(cornerRadius: 12))
      .contentShape(.rect(cornerRadius: 12))
    }
    .buttonStyle(.plain)  // plain: the tile is drawn here, filled by its state
    .onHover { hovered = $0 }
    .help(Text(verbatim: tile.shown.label))
    .accessibilityLabel(Text(verbatim: tile.shown.label))
    .accessibilityAddTraits(tile.picked ? .isSelected : [])
  }

  /// The design's fills (not the vibrant `.fill` styles, which wash out on the light popover): primary at 5–6 %, 8–10 %
  /// under the pointer; the tile in use is primary, its text the window's background.
  private var fill: Color {
    if tile.picked { return .primary }
    return .primary.opacity(hovered ? (colorScheme == .dark ? 0.10 : 0.08) : (colorScheme == .dark ? 0.06 : 0.05))
  }
}

/// The versions of the family in use, newest first, the one in use filled.
private struct VersionRow: View {
  let versions: [ModelVersion]
  let picked: String
  let pick: (String) -> Void

  var body: some View {
    HStack(spacing: 2) {
      ForEach(versions, id: \.value) { version in
        let on = version.value == picked
        Button {
          pick(version.value)
        } label: {
          Text(verbatim: GuiFeed.modelNumber(version))
            .font(.system(size: 13, weight: on ? .semibold : .regular))
            .monospacedDigit()
            .foregroundStyle(on ? .primary : .secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background(on ? AnyShapeStyle(.primary.opacity(0.12)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)  // plain: drawn as a segment of the row
        .help(Text(verbatim: version.label))
        .accessibilityLabel(Text(verbatim: version.label))
        .accessibilityAddTraits(on ? .isSelected : [])
      }
    }
    .padding(3)
    .background(.primary.opacity(0.05), in: .rect(cornerRadius: 11))
  }
}

private struct SearchField: View {
  @Binding var text: String

  var body: some View {
    HStack(spacing: 7) {
      Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary)
      TextField(String(ui: "搜索模型"), text: $text)
        .textFieldStyle(.plain)
        .font(.system(size: 13))
    }
    .padding(.horizontal, 10)
    .frame(height: 32)
    .background(.primary.opacity(0.05), in: .rect(cornerRadius: 9))
  }
}
