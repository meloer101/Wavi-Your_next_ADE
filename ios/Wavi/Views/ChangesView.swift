// Git · 变更 (PRD F22 v1.354, Figma D1 `2645:1781`, D3 `2645:1961`, D5 `2645:2180`, D6 `2645:2266`): what the session's
// worktree changed, as an inset grouped list — the branch against its base, 未提交 against HEAD, 已提交 against the branch
// it left, each file with its line counts (a file opens its diff), and the branch's PR. Floating at the bottom, the ship
// bar (Ship Bar `2630:280`): a line that says where the branch stands, the one next exit as the main button (PRD F16:
// 合并到 main 并推送 / 创建 PR / 推送到 PR #N / 打开 PR #N), and … with the other exit, the PR on GitHub and 归档 (F15).
// A blocked exit says why when tapped; an exit's progress is a sheet.
import SwiftUI

struct ChangesView: View {
  let id: String
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  @ScaledMetric(relativeTo: .caption) private var letterWidth: CGFloat = 12
  @State private var data: GitChanges?
  @State private var error: String?
  @State private var exits: RemoteExits?
  @State private var exitsError: String?
  @State private var busy: String?
  @State private var sheet = false
  @State private var archiving = false
  @State private var alert: (title: String, message: String)?

  private static let prState = ["open": String(localized: "已打开"), "draft": String(localized: "草稿"), "merged": String(localized: "已合并"), "closed": String(localized: "已关闭")]

  var body: some View {
    let ship = model.session(id)?.ship
    Group {
      if let data {
        list(data)
      } else if let error {
        EmptyState(title: error, action: String(localized: "重试")) { Task { await load() } }
      } else {
        Spinner(color: .textSecondary).frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel("正在读取变更")
      }
    }
    .background(Color.bgApp)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .principal) {
        VStack(spacing: 2) {
          Text("变更").font(.ui(.headline)).foregroundStyle(Color.textPrimary)
          if let title = model.session(id)?.title { Text(title).font(.ui(.footnote)).foregroundStyle(Color.textSecondary).lineLimit(1) }
        }
      }
    }
    .safeAreaBar(edge: .bottom) { footer(ship) }
    .task { await load() }
    // An exit that ends changes what is left to ship: read it all again.
    .onChange(of: ship == nil) { _, ended in if ended { Task { await load() } } }
    .sheet(isPresented: $sheet) { ShipSheet(session: id) }
    .alert(alert?.title ?? "", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
      Button("好", role: .cancel) {}
    } message: {
      Text(alert?.message ?? "")
    }
  }

  @ViewBuilder
  private func list(_ data: GitChanges) -> some View {
    let all = data.uncommitted + data.committed
    if all.isEmpty {
      EmptyState(title: String(localized: "没有改动"))
    } else {
      changedFiles(data, all)
    }
  }

  private func changedFiles(_ data: GitChanges, _ all: [GitFileChange]) -> some View {
    List {
      Section {
        HStack(spacing: 12) {
          Image(systemName: "arrow.trianglehead.branch").font(.ui(.body)).foregroundStyle(Color.textPrimary).frame(width: 24)
          VStack(alignment: .leading, spacing: 2) {
            Text(data.branch.map { b in data.base.map { "\(b) → \($0)" } ?? b } ?? String(localized: "变更")).font(.ui(.body)).lineLimit(1)
            Text(aheadBehind(data)).font(.ui(.footnote)).foregroundStyle(Color.textSecondary)
          }
          Spacer(minLength: 0)
          Counts(added: all.reduce(0) { $0 + ($1.added ?? 0) }, removed: all.reduce(0) { $0 + ($1.removed ?? 0) })
        }
        if let exits, let pr = exits.pr, let url = URL(string: pr.url) {
          Button { openURL(url) } label: {
            HStack(spacing: 12) {
              Image(systemName: "arrow.trianglehead.pull").foregroundStyle(Color.statusDone).frame(width: 24)
              Text("PR #\(pr.number) · \(Self.prState[pr.state] ?? pr.state)").foregroundStyle(Color.textPrimary)
              Spacer(minLength: 0)
              Image(systemName: "arrow.up.forward.square").foregroundStyle(Color.textHint)
            }
          }
        } else if let exits, let line = prLine(exits) {
          Label(line, systemImage: "arrow.trianglehead.pull").font(.ui(.subheadline)).foregroundStyle(Color.textSecondary)
        }
      }
      if !data.uncommitted.isEmpty {
        Section(String(localized: "未提交 · \(data.uncommitted.count)")) {
          ForEach(data.uncommitted, id: \.path) { file($0, scope: "uncommitted", in: data) }
        }
      }
      if !data.committed.isEmpty {
        Section(String(localized: "已提交 · \(data.ahead) 个提交")) {
          ForEach(data.committed, id: \.path) { file($0, scope: "committed", in: data) }
        }
      }
    }
    .listStyle(.insetGrouped)
    .refreshable { await load() }
  }

  private func aheadBehind(_ d: GitChanges) -> String {
    String(localized: "领先 \(d.ahead) · 落后 \(d.behind)")
  }

  /// Every file a diff can open, in the page's order: the diff page steps through them (Figma D2).
  private func diffFiles(_ data: GitChanges) -> [DiffFile] {
    let all = data.uncommitted.map { ($0, "uncommitted") } + data.committed.map { ($0, "committed") }
    return all.filter { $0.0.nested != true && $0.0.tooLarge != true }
      .map { DiffFile(path: $0.0.path, scope: $0.1, oldPath: $0.0.oldPath, untracked: $0.0.untracked == true) }
  }

  private func file(_ f: GitFileChange, scope: String, in data: GitChanges) -> some View {
    let (name, dir) = splitPath(f.path)
    let status = f.untracked == true ? "A" : f.status
    let openable = f.nested != true && f.tooLarge != true
    let letter: Color = switch status {
    case "A": .diffAddFg
    case "D": .diffDelFg
    default: .noticeWarning
    }
    let files = diffFiles(data)
    let index = files.firstIndex { $0.path == f.path && $0.scope == scope } ?? 0
    return NavigationLink(value: Route.diff(session: id, files: files, index: index)) {
      HStack(spacing: 12) {
        Text(status).font(.mono(.caption, medium: true)).foregroundStyle(letter).frame(width: letterWidth)
        VStack(alignment: .leading, spacing: 2) {
          Text(name).font(.ui(.body)).foregroundStyle(Color.textPrimary).lineLimit(1)
          if !dir.isEmpty { Text(dir).font(.ui(.footnote)).foregroundStyle(Color.textHint).lineLimit(1) }
        }
        Spacer(minLength: 0)
        Counts(added: f.added, removed: f.removed)
      }
    }
    .disabled(!openable)
  }

  @ViewBuilder
  private func footer(_ ship: RemoteShip?) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      if let ship {
        // 出口进行中 (D4's bar): only the line, which opens the progress sheet.
        Button { sheet = true } label: {
          HStack(spacing: 8) {
            StatusGlyph(status: ship.error != nil ? .error : ship.stage == .glance ? .needsYou : .running)
            Text(ship.title).font(.ui(.subheadline)).foregroundStyle(Color.textPrimary).lineLimit(1)
            Spacer(minLength: 0)
            Text(ship.error != nil ? String(localized: "没有完成") : ship.stage == .glance ? String(localized: "等你看一眼") : ship.steps.first { $0.state == .working }?.label ?? "")
              .font(.ui(.footnote)).foregroundStyle(ship.error != nil ? Color.statusError : Color.textSecondary).lineLimit(1)
          }
          .frame(minHeight: Metric.touch)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      } else if let exits {
        if let primary = exits.primary {
          HStack(spacing: 6) {
            StatusGlyph(status: primary.blocker == nil ? .doneUnread : .needsYou)
            Text(primary.blocker ?? String(localized: "可以\(primary.label)")).font(.ui(.footnote)).foregroundStyle(Color.textSecondary).lineLimit(2)
          }
        }
        HStack(spacing: 10) {
          if let primary = exits.primary { exitButton(primary, primary: true) }
          moreMenu(exits)
        }
      } else if let exitsError {
        Notice(tone: .warning, message: exitsError)
      }
    }
    .padding(14)
    .glass(30)
    .padding(.horizontal, Metric.margin)
    .padding(.top, 8)
    .confirmationDialog("归档这个 worktree？", isPresented: $archiving, titleVisibility: .visible) {
      Button("归档", role: .destructive) { Task { await archive() } }
    } message: {
      Text("停止它的 agent 并从列表里收起，文件夹留着，可以在 Mac 上恢复")
    }
  }

  /// D3: the other exit, the PR on GitHub, 归档….
  private func moreMenu(_ exits: RemoteExits) -> some View {
    Menu {
      if let secondary = exits.secondary {
        Button(secondary.label, systemImage: secondary.kind == "pr" ? "arrow.trianglehead.pull" : "arrow.up") { Task { await go(secondary) } }
      }
      if let pr = exits.pr, let url = URL(string: pr.url) {
        Button("在 GitHub 打开", systemImage: "arrow.up.forward.square") { openURL(url) }
      }
      Divider()
      Button("归档…", systemImage: "archivebox", role: .destructive) {
        if let blocker = exits.archive.blocker { alert = (String(localized: "现在不能归档"), blocker) } else { archiving = true }
      }
    } label: {
      Image(systemName: "ellipsis").font(.ui(.body, medium: true)).foregroundStyle(Color.textPrimary)
        .frame(width: Metric.control, height: Metric.control)
        .background(Color.fillStrong, in: Circle())
    }
    .accessibilityLabel("其余出口")
  }

  private func exitButton(_ exit: RemoteExit, primary: Bool = false) -> some View {
    Button { Task { await go(exit) } } label: {
      if busy == exit.kind { Spinner(color: primary ? .solidOn : .textPrimary) } else { Text(exit.label).lineLimit(1) }
    }
    .buttonStyle(.wavi(primary: primary))
    .opacity(exit.blocker == nil ? 1 : 0.4)
  }

  /// 45I's PR line: the branch's PR, or that there is none (and whether the base is protected).
  private func prLine(_ e: RemoteExits) -> String? {
    if let pr = e.pr { return "PR #\(pr.number) · \(Self.prState[pr.state] ?? pr.state)" }
    let offersPr = [e.primary, e.secondary].contains { $0?.kind == "pr" }
    if !offersPr && e.baseProtected == nil { return nil }
    if e.baseProtected == true, let base = e.base { return String(localized: "还没有 PR · \(base) 有分支保护") }
    return String(localized: "还没有 PR")
  }

  private func load() async {
    async let changes = model.call(.changes(session: id))
    async let exitsResult = model.call(.exits(session: id))
    let (c, e) = await (changes, exitsResult)
    if let d = c.decode(GitChanges.self) { data = d; error = nil } else { error = c.error }
    exits = e.decode(RemoteExits.self)
    exitsError = e.error
  }

  private func go(_ exit: RemoteExit) async {
    if let blocker = exit.blocker { alert = (String(localized: "现在不能\(exit.label)"), blocker); return }
    if exit.kind == "open-pr" {
      if let url = exit.url.flatMap(URL.init(string:)) { openURL(url) }
      return
    }
    busy = exit.kind
    let result = await model.call(.ship(session: id, action: .start(exit: exit.kind)))
    busy = nil
    if let failure = result.error { alert = (String(localized: "没有开始"), failure) } else { sheet = true }
  }

  private func archive() async {
    busy = "archive"
    let result = await model.call(.archive(session: id))
    busy = nil
    // The session goes with its worktree: back to the list, not to a page about a session that is gone.
    if let failure = result.error { alert = (String(localized: "没有归档"), failure) } else { model.showList() }
  }
}

/// 出口进度 (Figma 63E4 / 63E5): an exit of Git · 变更 running on the Mac (PRD F16 v1.78) — the agent writes the text, the
/// phone gets a last look and may edit it, then Wavi commits, merges, pushes or opens the PR. 在后台继续 closes the sheet;
/// the run goes on on the Mac.
struct ShipSheet: View {
  let session: String
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var texts: RemoteShip.Texts?
  @State private var seededFor = ""
  @State private var pending = false
  @State private var debounce: Task<Void, Never>?
  @State private var busy: String?
  @State private var error: String?

  var body: some View {
    let ship = model.session(session)?.ship
    FittedSheet {
      VStack(alignment: .leading, spacing: 16) {
        if let ship { running(ship) } else { finishedContent }
      }
    } actions: {
      if let ship { buttons(ship) } else { Button("完成") { dismiss() }.buttonStyle(.wavi(primary: true)) }
    }
    .onChange(of: ship, initial: true) { _, ship in seed(ship) }
  }

  private func editable(_ ship: RemoteShip) -> Bool { (ship.stage == .glance || ship.error != nil) && !ship.fields.isEmpty }

  /// The fields start from what the agent wrote each time the run reaches a new stage (or fails); while they can be
  /// edited, later pushes (the echo of what is being typed) do not overwrite them.
  private func seed(_ ship: RemoteShip?) {
    guard let ship else {
      seededFor = ""
      texts = nil
      return
    }
    let key = "\(ship.stage.rawValue):\(ship.error?.step ?? "")"
    if !editable(ship) || seededFor != key {
      seededFor = key
      texts = ship.texts
    }
  }

  @ViewBuilder
  private func running(_ ship: RemoteShip) -> some View {
    Text(ship.title).font(.ui(.title2)).foregroundStyle(Color.textPrimary)
    if let texts, editable(ship) || ship.stage == .running,
      ship.fields.contains(where: { $0 != "draft" && !(value(texts, $0)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
      ForEach(ship.fields.filter { $0 != "draft" }, id: \.self) { field in
        VStack(alignment: .leading, spacing: 8) {
          if ship.fields.count > 1 { Text(["commit": String(localized: "提交说明"), "title": String(localized: "标题"), "body": String(localized: "正文")][field] ?? field).font(.ui(.footnote, medium: true)).foregroundStyle(Color.textSecondary) }
          TextField("", text: binding(field), axis: field == "title" ? .horizontal : .vertical)
            .font(.mono(field == "body" ? .caption : .footnote))
            .lineLimit(field == "title" ? 1...1 : 1...10)
            .disabled(!editable(ship))
            .foregroundStyle(Color.textPrimary)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .background(Color.bgGrouped, in: RoundedRectangle(cornerRadius: Metric.radiusControl))
        }
      }
      if ship.fields.contains("draft") && editable(ship) {
        Button { edit { $0.draft.toggle() } } label: {
          HStack(spacing: 8) {
            Icon(texts.draft ? "checkmark.square" : "square", size: 20)
            Text("草稿").font(.ui(.subheadline))
          }
          .foregroundStyle(Color.textPrimary)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(texts.draft ? .isSelected : [])
      }
    }
    VStack(alignment: .leading, spacing: 12) {
      ForEach(ship.steps) { step in
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 8) {
            StepMark(state: step.state)
            Text(step.label).font(.ui(.callout)).foregroundStyle(step.state == .pending ? Color.textSecondary : Color.textPrimary).lineLimit(1)
            Spacer(minLength: 0)
            if let note = step.note { Text(note).font(.mono(.caption)).foregroundStyle(Color.textSecondary).lineLimit(1) }
          }
          if let failure = ship.error, failure.step == step.id {
            VStack(alignment: .leading, spacing: 4) {
              Text(failure.message).font(.ui(.subheadline, medium: true)).foregroundStyle(Color.noticeDanger)
              if let output = failure.output { Text(output).font(.mono(.caption)).foregroundStyle(Color.textSecondary).lineLimit(8) }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.bgGrouped, in: RoundedRectangle(cornerRadius: Metric.radiusControl))
          }
        }
      }
    }
  }

  /// The answers, pinned under what the sheet shows (63E4 / 63E5).
  @ViewBuilder
  private func buttons(_ ship: RemoteShip) -> some View {
    if let error { Notice(tone: .danger, message: error) }
    if let failure = ship.error {
      ButtonRow {
        if failure.conflicts { action(String(localized: "交给 \(ship.agent) 解"), "conflicts", .conflicts) }
        if failure.pushRefused { action(String(localized: "改为创建 PR"), "switch", .switchPr) }
        action(String(localized: "重试"), "retry", .retry, primary: true)
      }
      action(String(localized: "取消"), "cancel", .cancel)
    } else if ship.stage == .glance {
      HStack(spacing: 8) {
        action(String(localized: "取消"), "cancel", .cancel).frame(maxWidth: 120)
        action(ship.submitLabel, "submit", .submit, primary: true)
      }
    } else if ship.stage == .writing {
      HStack(spacing: 8) {
        action(String(localized: "取消"), "cancel", .cancel).frame(maxWidth: 120)
        Button("在后台继续") { close() }.buttonStyle(.wavi)
      }
    } else {
      Button("在后台继续") { close() }.buttonStyle(.wavi)
    }
  }

  @ViewBuilder
  private var finishedContent: some View {
    HStack(spacing: 8) {
      StatusGlyph(status: model.session(session)?.shipNotice != nil ? .doneUnread : .idle)
      Text(model.session(session)?.shipNotice ?? String(localized: "这个出口已经结束了")).font(.ui(.callout)).foregroundStyle(Color.textPrimary)
    }
  }

  private func value(_ t: RemoteShip.Texts, _ field: String) -> String {
    field == "commit" ? t.commit : field == "title" ? t.title : t.body
  }

  private func binding(_ field: String) -> Binding<String> {
    Binding(get: { texts.map { value($0, field) } ?? "" }, set: { new in
      edit { t in
        if field == "commit" { t.commit = new } else if field == "title" { t.title = new } else { t.body = new }
      }
    })
  }

  /// Edits reach the Mac 400 ms after the last keystroke (and at once before going ahead).
  private func edit(_ change: (inout RemoteShip.Texts) -> Void) {
    guard var t = texts else { return }
    change(&t)
    texts = t
    pending = true
    debounce?.cancel()
    debounce = Task {
      try? await Task.sleep(for: .milliseconds(400))
      if !Task.isCancelled { _ = await flush() }
    }
  }

  private func flush() async -> Bool {
    debounce?.cancel()
    guard pending, let texts else { return true }
    pending = false
    let result = await model.call(.ship(session: session, action: .edit(texts)))
    if let failure = result.error { error = failure }
    return result.error == nil
  }

  private func action(_ label: String, _ key: String, _ action: ShipAction, primary: Bool = false) -> some View {
    Button {
      busy = key
      error = nil
      Task {
        // Cancelling drops the text anyway; anything else goes with the latest edit.
        if key != "cancel", !(await flush()) {
          busy = nil
          return
        }
        let result = await model.call(.ship(session: session, action: action))
        busy = nil
        if let failure = result.error { error = failure } else if key == "cancel" { dismiss() }
      }
    } label: {
      if busy == key { Spinner(color: primary ? .solidOn : .textPrimary) } else { Text(label).lineLimit(1) }
    }
    .buttonStyle(.wavi(primary: primary))
    .disabled(busy != nil)
  }

  private func close() {
    Task { _ = await flush() }
    dismiss()
  }
}

/// An exit step (Figma 63E4 / 63E5): a turning arc while it runs, a check when done, ✗ when it failed, a ring before.
private struct StepMark: View {
  let state: RemoteShip.StepState

  var body: some View {
    switch state {
    case .working: Spinner(color: .textSecondary)
    case .done: Icon("checkmark", size: 14).foregroundStyle(Color.textSecondary).frame(width: 14, height: 14)
    case .failed: Icon("xmark", size: 14).foregroundStyle(Color.statusError).frame(width: 14, height: 14)
    case .pending: Circle().strokeBorder(Color.textHint, lineWidth: 1.5).frame(width: 14, height: 14)
    }
  }
}
