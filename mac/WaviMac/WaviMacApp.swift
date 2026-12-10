// The native Mac app (PRD §6.21): the main window shell (ROADMAP N3 unit 1) on the user's workspace (WorkspaceStore;
// PreviewData with `-WaviPreview`); its CLI sessions are live terminals in the pty daemon (unit 2).
import SwiftUI
import WaviCore

@main
struct WaviMacApp: App {
  private let launch: LaunchPreview
  @State private var store: WorkspaceStore
  @State private var terminals: Terminals
  @State private var chats: ChatStore
  @State private var overlays: Overlays
  @State private var prompts: PromptStore
  @State private var guis: GuiSessions
  @State private var watches = WorktreeWatches()
  @State private var gitGraphs: GitGraphStore
  @State private var worktreeServices: WorktreeServices
  /// The toolbar's git button: each worktree's next step, its runs and result line (PRD F16).
  @State private var gitButtons: GitButtons
  @State private var dispatch: DispatchHub
  /// The iOS 模拟器 view's one service (helpers stop at quit).
  private let simulators: Simulators

  init() {
    #if DEBUG
      // A flag without a value (`-WaviPreview`) would leave the next word unpaired, and AppKit opens unpaired words as
      // documents, which keeps the main window from opening.
      UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO"])
    #endif
    let launch = LaunchPreview.fromDefaults()
    self.launch = launch
    let store = WorkspaceStore.atLaunch()
    _store = State(initialValue: store)
    let terminals = Terminals()
    _terminals = State(initialValue: terminals)
    store.prepareLaunch = { [hooks = terminals.hooks] in await hooks.prepare($0, $1, $2, $3) }
    // The one RepoScriptsService (`<profile>/repo-scripts.json`): every terminal's TR_PORT, the setup scripts.
    if !store.isPreview {
      store.repoScripts = RepoScriptsService(
        path: (AppProfile.dir as NSString).appendingPathComponent("repo-scripts.json"),
        lang: Bundle.main.preferredLocalizations.first == "en" ? .en : .zh)
    }
    terminals.panel.workspace = store
    store.launchIssues = terminals.issues
    // A workspace's GUI sessions get their chats and prompts from their agents (GuiSessions); the preview's are drawn.
    let chats = store.isPreview ? ChatStore() : ChatStore(sessions: [:])
    _chats = State(initialValue: chats)
    let prompts = store.isPreview ? PromptStore.preview(chats) : PromptStore()
    _prompts = State(initialValue: prompts)
    let guis = GuiSessions(store: store, terminals: terminals, chats: chats, prompts: prompts)
    _guis = State(initialValue: guis)
    // `wavi` for this profile's sessions (PRD F21): its requests, confirms and reports.
    let dispatch = DispatchHub(store: store, terminals: terminals, guis: guis)
    _dispatch = State(initialValue: dispatch)
    let gitGraphs = GitGraphStore()
    _gitGraphs = State(initialValue: gitGraphs)
    let worktreeServices = WorktreeServices.atLaunch()
    _worktreeServices = State(initialValue: worktreeServices)
    let gitButtons = GitButtons(
      services: worktreeServices, store: store, terminals: terminals, guis: guis, chats: chats)
    _gitButtons = State(initialValue: gitButtons)
    var simulators = store.isPreview ? Simulators.preview() : Simulators.live(userData: AppProfile.dir)
    #if DEBUG
      if let check = SimulatorPanelCheck.simulatorsIfRequested() { simulators = check }
    #endif
    simulators.stopAllAtQuit()
    self.simulators = simulators
    let overlays = Overlays(launch: launch)
    _overlays = State(initialValue: overlays)
    NSApplication.shared.appearance = AppTheme.atLaunch(override: launch.appearance)
    NotificationClicks.install(overlays)
    Task.detached(priority: .background) { PastedImages.sweep() }
    #if DEBUG
      WindowSnapshot.scheduleIfRequested()
      KeyCheck.scheduleIfRequested(chats, session: launch.session ?? "cookie")
      PromptCheck.scheduleIfRequested(prompts, chats, session: launch.session ?? "cookie")
      PaletteCheck.scheduleIfRequested(chats, overlays)
      NewSessionCheck.scheduleIfRequested()
      OverviewCheck.scheduleIfRequested(chats)
      TaskBoardCheck.scheduleIfRequested(store)
      GitHubBoardCheck.scheduleIfRequested(store)
      SettingsCheck.scheduleIfRequested(overlays, launch: launch)
      StatusCheck.scheduleIfRequested()
      ModelCheck.scheduleIfRequested(store, terminals)
      HookCheck.scheduleIfRequested(store, terminals)
      FilesPanelCheck.scheduleIfRequested(store, terminals)
      GitPanelCheck.scheduleIfRequested(store, terminals, gitGraphs)
      GitActionsCheck.scheduleIfRequested(store, terminals, gitGraphs)
      PanelTerminalCheck.scheduleIfRequested(store, terminals)
      WorktreeCheck.scheduleIfRequested(store, terminals, overlays)
      SimulatorPanelCheck.scheduleIfRequested(terminals)
      GuiCheck.scheduleIfRequested(store, terminals, guis, chats, prompts)
      GitButtonCheck.scheduleIfRequested(store, gitButtons)
      ArchiveCheck.scheduleIfRequested(store, gitButtons, overlays)
      DispatchCheck.scheduleIfRequested(store, terminals, guis, chats, dispatch)
      SplitCheck.scheduleIfRequested(store, terminals)
      WelcomeCheck.scheduleIfRequested(store)
    #endif
  }

  var body: some Scene {
    Window("Wavi", id: "main") {
      MainWindow(store: store, launch: launch)
        .environment(terminals)
        .environment(chats)
        .environment(overlays)
        .environment(prompts)
        .environment(guis)
        .environment(watches)
        .environment(gitGraphs)
        .environment(worktreeServices)
        .environment(gitButtons)
        .environment(\.simulators, simulators)
        .environment(store)
        .environment(dispatch)
        .task {
          await terminals.connect()
          await guis.connected()
        }
        .task {
          await store.load()
          await dispatch.start()
        }
        .task { await worktreeServices.follow(store) }
        .task { await gitButtons.autoArchiver?.follow() }
    }
    .defaultSize(width: 1440, height: 900)
    .windowToolbarStyle(.unified)
    .commands {
      OverlayCommands(overlays: overlays)
      OpenProjectCommands()
      SplitCommands()
    }
    SettingsScene()
  }
}
