// Diffs (Figma 63C7 / 63C8): the full numbered view (old / new gutters, sign, code; hunk rows), the few-line MiniDiff
// under an Edit row in the conversation (61B), the tool detail (an Edit's diff, or another tool's 输入 and 输出) and one
// file of Git · 变更.
import SwiftUI

struct DiffView: View {
  let rows: [DiffRow]
  /// The line-number and sign columns grow with the code's text size.
  @ScaledMetric(relativeTo: .caption) private var gutter: CGFloat = 36
  @ScaledMetric(relativeTo: .caption) private var signWidth: CGFloat = 20

  // Lines never wrap: the view scrolls both ways, every row as wide as the widest line (and at least the screen), from
  // the top left. A VStack, not lazy, so it knows the widest line (a diff comes cut at 400 lines).
  var body: some View {
    GeometryReader { geo in
      ScrollView([.horizontal, .vertical]) {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            switch row {
            case .hunk(let text):
              HStack(spacing: 0) {
                Color.clear.frame(width: gutter * 2 + signWidth, height: 0)
                Text(text).foregroundStyle(Color.textSecondary).fixedSize()
              }
              .frame(minWidth: geo.size.width, maxWidth: .infinity, minHeight: 20, alignment: .leading)
              .background(Color.fillSubtle)
            case .line(let sign, let old, let new, let code):
              HStack(spacing: 0) {
                Text(old.map(String.init) ?? "").frame(width: gutter, alignment: .trailing).foregroundStyle(Color.textSecondary)
                Text(new.map(String.init) ?? "").frame(width: gutter, alignment: .trailing).foregroundStyle(Color.textSecondary)
                Text(sign == "-" ? "−" : String(sign)).frame(width: signWidth).foregroundStyle(sign == "+" ? Color.diffAddFg : sign == "-" ? Color.diffDelFg : Color.textSecondary)
                Text(code).foregroundStyle(Color.textPrimary).fixedSize().padding(.trailing, 16)
              }
              .frame(minWidth: geo.size.width, maxWidth: .infinity, minHeight: 20, alignment: .leading)
              .background(sign == "+" ? Color.diffAddBg : sign == "-" ? Color.diffDelBg : .clear)
            }
          }
        }
        .font(.mono(.caption))
        .fixedSize()
        .frame(minHeight: geo.size.height, alignment: .top)
      }
    }
    .background(Color.bgGrouped)
  }
}

/// The first lines of an Edit, under its row.
struct MiniDiff: View {
  let lines: [String]

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
        let sign = line.first == "+" || line.first == "-" ? line.first! : " "
        HStack(spacing: 8) {
          Text(sign == "-" ? "−" : String(sign)).foregroundStyle(sign == "+" ? Color.diffAddFg : sign == "-" ? Color.diffDelFg : Color.textSecondary)
          Text(String(line.dropFirst())).foregroundStyle(sign == " " ? Color.textSecondary : Color.textPrimary).lineLimit(1)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .background(sign == "+" ? Color.diffAddBg : sign == "-" ? Color.diffDelBg : .clear)
      }
    }
    .font(.mono(.caption))
    .padding(.vertical, 8)
    .background(Color.bgGrouped, in: RoundedRectangle(cornerRadius: Metric.radiusControl))
  }
}

struct NavTitle: View {
  let title: String
  let subtitle: String

  var body: some View {
    VStack(spacing: 2) {
      Text(title).font(.ui(.headline)).foregroundStyle(Color.textPrimary).lineLimit(1)
      Text(subtitle).font(.ui(.footnote)).foregroundStyle(Color.textSecondary).lineLimit(1)
    }
  }
}

/// 工具详情 (45D): an Edit / Write as its full numbered diff; any other tool call as its input and output.
struct ToolView: View {
  let session: String
  let item: String
  /// What WaviTests/ShellShots hands the page instead of the conversation (the repo has no stand-in Mac).
  var fixture: ChatItem?
  @Environment(AppModel.self) private var model
  @Environment(\.toolText) private var words

  /// Selectable text on the grouped page's raised box.
  private func box(_ text: some View) -> some View {
    text.lineSpacing(4).textSelection(.enabled)
      .frame(maxWidth: .infinity, alignment: .leading).padding(12)
      .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: Metric.radiusControl))
  }

  private func firstLine(_ text: String) -> String { text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? "" }

  /// 运行中, else 退出 N when the agent said (Codex), else 完成 / 出错; then how long it took when known (a subagent).
  private func toolStatus(_ tool: ChatItem) -> String {
    let state = tool.state == "running" ? String(localized: "运行中")
      : tool.exit.map { String(localized: "退出 \($0)") } ?? (tool.state == "error" ? String(localized: "出错") : String(localized: "完成"))
    guard tool.state != "running", let ms = tool.ms, ms.isFinite, ms >= 0 else { return state }
    let seconds = wholeSeconds(ms)
    let time = seconds < 60 ? String(localized: "\(seconds) 秒") : String(localized: "\(seconds / 60) 分 \(seconds % 60) 秒")
    return "\(state) · \(time)"
  }

  var body: some View {
    let tool = fixture ?? (model.watching == session ? model.conversation?.feed.items.first { $0.id == item && $0.kind == "tool" } : nil)
    Group {
      if let tool, let diff = tool.diff {
        VStack(spacing: 0) {
          DiffView(rows: hunkRows(diff.hunks))
          if diff.truncated { Text("只显示了前 400 行").font(.ui(.footnote)).foregroundStyle(Color.textSecondary).frame(maxWidth: .infinity).padding(12).background(Color.bgGrouped) }
        }
        .toolbar {
          ToolbarItem(placement: .principal) {
            let (name, dir) = splitPath(diff.path)
            NavTitle(title: name, subtitle: [dir, tool.name ?? "", String(localized: "\(diff.hunks.count) 处")].filter { !$0.isEmpty }.joined(separator: " · "))
          }
          ToolbarItem(placement: .topBarTrailing) { Counts(added: diff.added, removed: diff.removed) }
        }
      } else if let tool {
        // Figma C6: the call as one line (运行 npm test), its state and time, then the input and the output in boxes.
        let phrase = words.phrase(tool)
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            Text(tool.name == "Bash" ? "命令" : "输入").font(.ui(.footnote)).foregroundStyle(Color.textSecondary)
            box(Text(tool.arg ?? "").font(.mono()).foregroundStyle(Color.textPrimary))
            if let output = tool.output, !output.isEmpty {
              Text("输出").font(.ui(.footnote)).foregroundStyle(Color.textSecondary).padding(.top, 16)
              box(Text(output).font(.mono(.caption)).foregroundStyle(tool.state == "error" ? Color.statusError : Color.textPrimary))
            }
          }
          .padding(Metric.margin)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .toolbar {
          ToolbarItem(placement: .principal) {
            NavTitle(title: [phrase.verb, firstLine(phrase.target)].filter { !$0.isEmpty }.joined(separator: " "), subtitle: toolStatus(tool))
          }
          ToolbarItem(placement: .topBarTrailing) {
            Button("复制", systemImage: "doc.on.doc") { UIPasteboard.general.string = tool.output.flatMap { $0.isEmpty ? nil : $0 } ?? tool.arg }
          }
        }
      } else {
        EmptyState(title: String(localized: "这次工具调用不在当前的对话里"))
      }
    }
    .background(Color.bgApp)
    .navigationBarTitleDisplayMode(.inline)
  }
}

/// The files one turn changed (Figma 62E 这一轮改了 N 个文件): each opens its tool call's diff.
struct TurnView: View {
  let session: String
  let tools: [String]
  @Environment(AppModel.self) private var model

  var body: some View {
    let ids = Set(tools)
    let calls = model.watching == session ? (model.conversation?.feed.items ?? []).filter { ids.contains($0.id) } : []
    // One row per file (a file edited three times is one row with its lines added up), opening its last edit.
    let items = Dictionary(grouping: calls) { $0.diff?.path ?? $0.arg ?? $0.id }.values
      .compactMap { group -> (ChatItem, Int, Int)? in
        guard let last = group.last else { return nil }
        return (last, group.reduce(0) { $0 + ($1.diff?.added ?? 0) }, group.reduce(0) { $0 + ($1.diff?.removed ?? 0) })
      }
      .sorted { $0.0.at < $1.0.at }
    Group {
      if items.isEmpty {
        EmptyState(title: String(localized: "这一轮的改动不在当前的对话里"))
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(items, id: \.0.id) { entry in
              let (item, added, removed) = entry
              let (name, dir) = splitPath(item.diff?.path ?? item.arg ?? "")
              NavigationLink(value: Route.tool(session: session, item: item.id)) {
                HStack(spacing: 12) {
                  VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.ui(.callout)).foregroundStyle(Color.textPrimary).lineLimit(1)
                    if !dir.isEmpty { Text(dir).font(.mono(.caption)).foregroundStyle(Color.textSecondary).lineLimit(1) }
                  }
                  Spacer(minLength: 0)
                  Counts(added: added, removed: removed)
                  Icon("chevron.right", size: 14).foregroundStyle(Color.textSecondary)
                }
                .padding(.horizontal, Metric.margin)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
              }
              .buttonStyle(RowStyle())
            }
          }
          .padding(.vertical, 8)
        }
      }
    }
    .background(Color.bgApp)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .principal) { NavTitle(title: String(localized: "这一轮的改动"), subtitle: String(localized: "\(items.count) 个文件")) }
    }
  }
}

/// One file of Git · 变更, drawn like 45D: `git diff` as numbered rows.
/// One file of Git · 变更 (Figma D2).
struct DiffFile: Hashable, Sendable {
  let path: String
  /// uncommitted / committed
  let scope: String
  let oldPath: String?
  let untracked: Bool
}

/// Figma D2: a changed file's unified diff, its folder and place among the page's files under the name, and ⌃ ⌄ to step
/// to the one before or after without going back.
struct FileDiffView: View {
  let session: String
  let files: [DiffFile]
  /// What WaviTests/ShellShots hands the page instead of the Mac's diff (every file shows it).
  var fixture: String?
  @State private var index: Int
  @Environment(AppModel.self) private var model
  @State private var rows: [DiffRow]?
  @State private var error: String?

  init(session: String, files: [DiffFile], index: Int, fixture: String? = nil) {
    self.session = session
    self.files = files
    self.fixture = fixture
    _index = State(initialValue: min(max(0, index), max(0, files.count - 1)))
  }

  struct Text_: Codable { let text: String? }

  var body: some View {
    let file = files.indices.contains(index) ? files[index] : nil
    let (name, dir) = splitPath(file?.path ?? "")
    Group {
      if let rows {
        if rows.isEmpty { EmptyState(title: String(localized: "没有可显示的文本改动")) } else { DiffView(rows: rows) }
      } else if let error {
        EmptyState(title: error)
      } else {
        Spinner(color: .textSecondary).frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel("正在读取改动")
      }
    }
    .background(Color.bgApp)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .principal) {
        NavTitle(title: name, subtitle: [String(dir.dropLast()), files.count > 1 ? "\(index + 1) / \(files.count)" : ""].filter { !$0.isEmpty }.joined(separator: " · "))
      }
      if files.count > 1 {
        ToolbarItemGroup(placement: .topBarTrailing) {
          Button("上一个文件", systemImage: "chevron.up") { index -= 1 }.disabled(index == 0)
          Button("下一个文件", systemImage: "chevron.down") { index += 1 }.disabled(index >= files.count - 1)
        }
      }
    }
    .task(id: index) {
      guard let file else { return }
      rows = nil
      error = nil
      if let fixture {
        rows = unifiedRows(fixture)
        return
      }
      let asked = index
      let result = await model.call(.diff(session: session, path: file.path, scope: file.scope, oldPath: file.oldPath, untracked: file.untracked))
      // Stepped to another file meanwhile: its own request answers.
      guard asked == index else { return }
      if let data = result.decode(Text_.self) { rows = unifiedRows(data.text ?? "") } else { error = failureText(result.error, String(localized: "没有读到改动")) }
    }
  }
}
