// The welcome page (PRD F18 · Figma 139L with projects, 139N without): the main area when no session is shown. The W
// and a greeting with the account's name, one short line, then the next step: the shortcuts once there are projects,
// else 打开项目… and the hint that a folder can be dropped in. When no agent CLI is found, a block with each agent's
// install command. A folder dropped anywhere on it opens as a project (src/renderer/app-shell/EmptyMain.tsx,
// empty-main.ts).
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WaviCore
import WaviKit

struct WelcomeView: View {
  let store: WorkspaceStore
  let opener: ProjectOpener
  @State private var name: String?
  @State private var dragging = false
  @State private var shown = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// Read once per run (UserFullName keeps it).
  private static let userName = UserFullName()
  /// Picked once per launch, so the line does not change every time the page comes back (EmptyMain.tsx QUOTE_DRAW).
  private static let quote = Double.random(in: 0..<1)

  var body: some View {
    let hasProjects = !store.shell.groups.isEmpty
    #if DEBUG
      let _ = WelcomeCheck.note(
        WelcomeCheck.Drawn(
          greeting: String(localized: Welcome.hello(hour: hour)), name: name, shortcuts: hasProjects,
          install: needsInstall, shown: shown, dragging: dragging),
        opener: opener)
    #endif
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Image("WaviMark")
          .resizable()
          .frame(width: 48.94, height: 36)
          .accessibilityHidden(true)
        Self.greeting(hour: hour, name: name ?? "")
          .font(.system(size: 28, weight: .medium))
          .lineLimit(1)
      }
      .frame(height: 36)
      .accessibilityAddTraits(.isHeader)
      .rise(shown, 0, reduceMotion)
      Group {
        if dragging {
          Text("松开就打开这个文件夹")
            .foregroundStyle(.primary)
        } else {
          let quote = Welcome.quote(Self.quote)
          HStack(spacing: 10) {
            Text(quote.text)
              .foregroundStyle(.secondary)
            if let by = quote.by {
              Text(verbatim: by)
                .foregroundStyle(.tertiary)
            }
          }
        }
      }
      .font(.system(size: 13))
      .frame(height: 16)
      .padding(.top, 12)
      .rise(shown, 1, reduceMotion)
      Group {
        if hasProjects {
          Shortcuts()
        } else {
          HStack(spacing: 12) {
            Button {
              opener.pick(agent: ProjectOpener.defaultAgent(store.agents))
            } label: {
              HStack(spacing: 4) {
                Text("打开项目…")
                Text(verbatim: "⌘O")
              }
            }
            .buttonStyle(.borderedProminent)
            Text("或把文件夹拖进窗口")
              .font(.system(size: 13))
              .foregroundStyle(.secondary)
          }
        }
      }
      .padding(.top, 40)
      .rise(shown, 2, reduceMotion)
      if needsInstall {
        InstallAgent()
          .padding(.top, 32)
          .rise(shown, 3, reduceMotion)
      }
    }
    // Figma 139L / 139N: a little above the middle.
    .padding(.bottom, 52)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .contentShape(.rect)
    .overlay {
      if dragging {
        RoundedRectangle(cornerRadius: 10)
          .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
          .padding(12)
          .allowsHitTesting(false)
      }
    }
    .dropDestination(for: URL.self) { urls, _ in
      dragging = false
      return Self.drop(urls, store: store, opener: opener)
    } isTargeted: {
      dragging = $0
    }
    .task {
      name = store.isPreview ? "Alex" : await Self.userName.value()
      show()
    }
    .task {
      // The page waits this long for the name at most, so the greeting does not change once it is on screen.
      try? await Task.sleep(for: .milliseconds(300))
      show()
    }
    .accessibilityElement(children: .contain)
    #if DEBUG
      .onAppear { WelcomeCheck.visible = true }
      .onDisappear { WelcomeCheck.visible = false }
    #endif
  }

  /// The hour the greeting is for: 3 pm in the preview (Figma 139L / 139N).
  private var hour: Int { store.isPreview ? 15 : Calendar.current.component(.hour, from: .now) }

  /// The install block shows once the agents were looked for and no agent CLI is on PATH (needsAgentInstall).
  private var needsInstall: Bool { store.agentsKnown && store.agents.agents.isEmpty }

  private func show() {
    guard !shown else { return }
    withAnimation(reduceMotion ? nil : .smooth(duration: 0.5)) { shown = true }
  }

  /// "下午好，Alex", or just "下午好" without a name (empty-main.ts greeting).
  static func greeting(hour: Int, name: String) -> Text {
    let hello = String(localized: Welcome.hello(hour: hour))
    return name.isEmpty ? Text(verbatim: hello) : Text("\(hello)，\(name)")
  }

  /// A folder dropped in opens as a project with the default agent; anything else is not taken.
  static func drop(_ urls: [URL], store: WorkspaceStore, opener: ProjectOpener) -> Bool {
    guard let folder = urls.first(where: isFolder) else { return false }
    opener.open(folder.path, agent: ProjectOpener.defaultAgent(store.agents))
    return true
  }

  private static func isFolder(_ url: URL) -> Bool {
    url.isFileURL && (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
  }
}

/// The welcome page's lines (empty-main.ts).
enum Welcome {
  /// 5–11 早上好 · 11–13 中午好 · 13–18 下午好 · 18–23 晚上好 · 23–5 夜深了.
  static func hello(hour: Int) -> LocalizedStringResource {
    switch hour {
    case 5..<11: "早上好"
    case 11..<13: "中午好"
    case 13..<18: "下午好"
    case 18..<23: "晚上好"
    default: "夜深了"
    }
  }

  struct Quote {
    let text: LocalizedStringResource
    /// Attribution, after the line in tertiary; none for our own lines.
    let by: String?
  }

  /// Short lines: classic programming maxims (attributed) and our own.
  static let quotes: [Quote] = [
    Quote(text: "先让它跑起来，再让它跑对，最后让它跑快", by: "Kent Beck"),
    Quote(text: "简单是可靠的前提", by: "Edsger Dijkstra"),
    Quote(text: "过早优化是万恶之源", by: "Donald Knuth"),
    Quote(text: "让 agent 去写，你来决定写什么。", by: nil),
    Quote(text: "一次只做一件事，但可以同时开很多个会话。", by: nil),
    Quote(text: "好的提交说明，是写给三个月后的自己。", by: nil),
    Quote(text: "先读懂 diff，再按合并。", by: nil),
  ]

  /// One line for a draw in [0, 1) (pickQuote).
  static func quote(_ draw: Double) -> Quote {
    quotes[min(quotes.count - 1, max(0, Int(draw * Double(quotes.count))))]
  }

  /// The picker when no agent is installed (INSTALLABLE_AGENTS); Claude Code first, the default.
  static let installable: [(name: String, command: String)] = [
    ("Claude Code", "npm i -g @anthropic-ai/claude-code"),
    ("Codex", "npm i -g @openai/codex"),
    ("Cursor", "curl https://cursor.com/install -fsS | bash"),
    ("Gemini", "npm i -g @google/gemini-cli"),
    ("Grok", "curl -fsSL https://x.ai/cli/install.sh | bash"),
  ]
}

/// ⌘K 跳转到 · ⇧⌘A 看板 · ⌘J 下一个等你处理 · ⌘O 打开项目 (Figma 139L Shortcuts).
private struct Shortcuts: View {
  var body: some View {
    HStack(spacing: 20) {
      item("⌘K", "跳转到")
      item("⇧⌘A", "看板")
      item("⌘J", "下一个等你处理")
      item("⌘O", "打开项目")
    }
    .font(.system(size: 12))
    .foregroundStyle(.secondary)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text("快捷键"))
  }

  private func item(_ keys: String, _ label: LocalizedStringKey) -> some View {
    HStack(spacing: 4) {
      Text(verbatim: keys)
        .fontWeight(.medium)
      Text(label)
    }
    .accessibilityElement(children: .combine)
  }
}

/// Figma 139N Install: what to install when no agent is found, one agent at a time, its command to copy.
private struct InstallAgent: View {
  @State private var selected = 0

  var body: some View {
    let agent = Welcome.installable[selected]
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        StatusGlyph(status: .waiting)
        Text("还没有装任何 agent，选一个装上：")
          .font(.system(size: 13))
      }
      HStack(spacing: 16) {
        ForEach(Welcome.installable.indices, id: \.self) { index in
          Button {
            selected = index
          } label: {
            Text(verbatim: Welcome.installable[index].name)
              .font(.system(size: 13, weight: index == selected ? .medium : .regular))
              .foregroundStyle(index == selected ? .primary : .secondary)
              .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(index == selected ? .isSelected : [])
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(Text("选择 agent"))
      HStack(spacing: 12) {
        Text(verbatim: agent.command)
          .font(.system(size: 12, design: .monospaced))
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
        Button("复制") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(agent.command, forType: .string)
        }
        .accessibilityLabel(Text("复制 \(agent.name) 安装命令"))
      }
      .padding(.leading, 12)
      .padding(.trailing, 4)
      .padding(.vertical, 4)
      .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 8))
    }
    .frame(width: 520, alignment: .leading)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text("安装 agent"))
  }
}

extension View {
  /// The welcome page's lines come in after the greeting, one after another (mark-entrance.ts, without the W's 合色).
  fileprivate func rise(_ shown: Bool, _ order: Int, _ reduceMotion: Bool) -> some View {
    opacity(shown || reduceMotion ? 1 : 0)
      .offset(y: shown || reduceMotion ? 0 : 6)
      .animation(reduceMotion ? nil : .smooth(duration: 0.4).delay(0.08 * Double(order)), value: shown)
  }
}
