// Debug builds only: `-WaviWelcomeCheck <out.json>` with `-WaviProfile <dir>` (an empty workspace.json, no agent CLI
// on the login shell's PATH: a temp HOME and ZDOTDIR, and `-WaviNoAgentApps YES` so agents installed as apps do not
// count) checks the welcome page (PRD F18) from inside the app, then quits
// (0 when every check passed): with no project it shows the greeting with the account's name, 打开项目… and the
// install block, and the sidebar has no project; a file dropped in is not taken; a folder dropped in becomes a
// project with a new session that the window shows; the same folder again shows that session instead of adding one;
// with the session closed the page comes back with the shortcuts in place of 打开项目…; ⌘O is in the 文件 menu.
// The drop goes through the page's own drop handler (WelcomeView.drop), not a drag session.
#if DEBUG
  import AppKit
  import WaviCore
  import WaviKit

  @MainActor
  enum WelcomeCheck {
    struct Drawn: Equatable {
      let greeting: String
      let name: String?
      let shortcuts: Bool
      let install: Bool
      let shown: Bool
      let dragging: Bool
    }

    /// The page as last drawn, and its opener.
    private(set) static var drawn: Drawn?
    private(set) static var opener: ProjectOpener?
    /// The page is on screen.
    static var visible = false

    static func note(_ drawn: Drawn, opener: ProjectOpener) -> Bool {
      self.drawn = drawn
      self.opener = opener
      return true
    }

    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(_ store: WorkspaceStore, _ defaults: UserDefaults = .standard) {
      guard let path = defaults.string(forKey: "WaviWelcomeCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          var results: [Result] = []
          await run(store) { results.append(Result(check: $0, pass: $1, detail: $2)) }
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          exit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(_ store: WorkspaceStore, check: (String, Bool, String) -> Void) async {
      guard !store.isPreview, UserDefaults.standard.string(forKey: "WaviProfile") != nil else {
        check("welcome", false, "launch with -WaviProfile <dir> and without -WaviPreview")
        return
      }
      for _ in 0..<50 where !(store.loaded && store.agentsKnown) { await settle() }
      await settle(3)
      let expected = String(localized: Welcome.hello(hour: Calendar.current.component(.hour, from: .now)))
      let name = await UserFullName().value()
      let first = drawn
      check(
        "with no project the main area is the welcome page: greeting with the account's name, 打开项目…, no shortcuts",
        store.file.projects.isEmpty && visible && first?.greeting == expected && first?.name == name
          && first?.shortcuts == false
          && first?.shown == true,
        "projects \(store.file.projects.count), greeting \(first?.greeting ?? "none"), "
          + "name read \(first?.name == name), shortcuts \(first?.shortcuts ?? false), shown \(first?.shown ?? false)")
      check(
        "with no agent CLI found the install block shows",
        store.agentsKnown && store.agents.agents.isEmpty && first?.install == true,
        "found \(store.agents.agents.map(\.rawValue).sorted()), install \(first?.install ?? false)")
      check(
        "the sidebar has no project", ModelCheck.sidebar.isEmpty && store.shell.groups.isEmpty,
        "sidebar \(ModelCheck.sidebar.map(\.name))")
      let item = NSApp.mainMenu?.items.lazy.compactMap(\.submenu).flatMap(\.items)
        .first { $0.keyEquivalent == "o" && $0.keyEquivalentModifierMask == .command }
      check(
        "⌘O 打开项目… is in the menus", item?.title == String(localized: "打开项目…"),
        "item \(item?.title ?? "none")")

      guard let opener else { return }
      let folder = (AppProfile.dir as NSString).appendingPathComponent("welcome-project")
      let file = (AppProfile.dir as NSString).appendingPathComponent("welcome-file.txt")
      try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
      FileManager.default.createFile(atPath: file, contents: Data("x".utf8))
      let tookFile = WelcomeView.drop([URL(fileURLWithPath: file)], store: store, opener: opener)
      check(
        "a file dropped in is not taken", !tookFile && store.file.projects.isEmpty,
        "taken \(tookFile), projects \(store.file.projects.count)")

      let tookFolder = WelcomeView.drop([URL(fileURLWithPath: folder)], store: store, opener: opener)
      await settle(3)
      let project = store.file.projects.first
      let session = store.file.sessions.first
      let shown = SplitCheck.layout?.active()
      let gone = !visible
      check(
        "a folder dropped in becomes a project with a new session, shown in place of the welcome page",
        tookFolder && store.file.projects.count == 1 && project?.rootPath == folder
          && project?.name == "welcome-project"
          && store.file.sessions.count == 1 && session?.kind == .agent(.claude) && shown == session?.id && gone,
        "projects \(store.file.projects.map(\.name)), sessions \(store.file.sessions.map { $0.kind.rawValue }), "
          + "shown \(shown ?? "nil"), welcome gone \(gone)")

      _ = WelcomeView.drop([URL(fileURLWithPath: folder)], store: store, opener: opener)
      await settle()
      check(
        "the same folder again shows its session, nothing added",
        store.file.projects.count == 1 && store.file.sessions.count == 1 && SplitCheck.layout?.active() == session?.id,
        "projects \(store.file.projects.count), sessions \(store.file.sessions.count)")

      if let id = session?.id { store.remove([id]) }
      await settle(3)
      let back = drawn
      check(
        "with its session closed the welcome page is back, the shortcuts in place of 打开项目…",
        store.file.sessions.isEmpty && visible && back?.shortcuts == true
          && store.shell.groups.count == 1,
        "sessions \(store.file.sessions.count), shortcuts \(back?.shortcuts ?? false), groups \(store.shell.groups.count)"
      )
      await store.flush()
    }

    private static func settle(_ times: Int = 1) async {
      for _ in 0..<times { try? await Task.sleep(for: .milliseconds(300)) }
    }
  }
#endif
