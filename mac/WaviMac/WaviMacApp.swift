// The native Mac app (PRD §6.21): the main window shell (ROADMAP N3 unit 1) on the user's workspace (WorkspaceStore;
// PreviewData with `-WaviPreview`); its CLI sessions are live terminals in the pty daemon (unit 2). Secondary windows
// (PRD F20 · 多窗口) are the second scene, one window per AppWindows record, over the same stores.
import SwiftUI
import WaviCore

@main
struct WaviMacApp: App {
  /// Quitting: 退出并结束所有会话…, and the logout notice to the daemon (Shell/Quit.swift).
  @NSApplicationDelegateAdaptor private var delegate: AppDelegate
  private let launch: LaunchPreview
  @State private var store: WorkspaceStore
  /// Every window's panes and the secondary windows (PRD F20 · 多窗口).
  @State private var windows: AppWindows
  @State private var terminals: Terminals
  @State private var chats: ChatStore
  @State private var overlays: Overlays
  @State private var prompts: PromptStore
  @State private var guis: GuiSessions
  @State private var watches = WorktreeWatches()
  @State private var gitGraphs: GitGraphStore
  @State private var worktreeServices: WorktreeServices
  /// 设置 · 自动化 and 手机's services: settings, schedules, issue pickup, the phone server.
  @State private var automation: Automation
  /// The sessions' listening ports (PRD F14).
  @State private var ports: SessionPorts
  /// The toolbar's git button: each worktree's next step, its runs and result line (PRD F16).
  @State private var gitButtons: GitButtons
  @State private var dispatch: DispatchHub
  /// The iOS 模拟器 view's one service (helpers stop at quit).
  private let simulators: Simulators
  /// Keeps the environment the app gives its children on the system proxy (PRD §6.18); nil in the preview.
  private let proxy: SystemProxyFollower?
  /// The worktree records' branches follow git's HEAD.
  private let branchSync: BranchSync

  init() {
    // First: everything below may write text (设置 · 外观 · 界面语言).
    AppLang.start()
    TerminalAppearance.registerBundledFonts()
    StillPopovers.start()
    #if DEBUG
      // A flag without a value (`-WaviPreview`) would leave the next word unpaired, and AppKit opens unpaired words as
      // documents, which keeps the main window from opening.
      UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO"])
      let phoneHost =
        AutomationPhoneCheck.prepareIfRequested() ?? AutomationFireCheck.prepareIfRequested()
        ?? RemoteWindowsCheck.prepareIfRequested()
    #else
      let phoneHost: String? = nil
    #endif
    let worktreeServices = WorktreeServices.atLaunch()
    _worktreeServices = State(initialValue: worktreeServices)
    let automation = Automation(gh: worktreeServices.gh, listenHost: phoneHost ?? "0.0.0.0")
    _automation = State(initialValue: automation)
    let launch = LaunchPreview.fromDefaults()
    self.launch = launch
    let store = WorkspaceStore.atLaunch()
    // Before anything starts a child: the first read is blocking (scutil, at most 2 s), as followSystemProxy is.
    proxy = store.isPreview ? nil : SystemProxyFollower.follow()
    _store = State(initialValue: store)
    let windows = AppWindows(store: store)
    _windows = State(initialValue: windows)
    let terminals = Terminals()
    _terminals = State(initialValue: terminals)
    #if DEBUG
      CheckExit.terminals = terminals
    #endif
    let ports = SessionPorts()
    _ports = State(initialValue: ports)
    store.prepareLaunch = { [hooks = terminals.hooks] in await hooks.prepare($0, $1, $2, $3) }
    terminals.onRefused = { [weak store] id in store?.spawnRefused(id) }
    terminals.hooks.onAgentSessionId = { [weak store] id, agentSessionId in
      store?.noteAgentSessionId(id, agentSessionId)
    }
    automation.connect(terminals.hooks)
    // The one RepoScriptsService (`<profile>/repo-scripts.json`): every terminal's TR_PORT, the setup scripts.
    if !store.isPreview {
      store.repoScripts = RepoScriptsService(
        path: (AppProfile.dir as NSString).appendingPathComponent("repo-scripts.json"),
        lang: AppLang.lang)
    }
    terminals.panel.workspace = store
    // The repository's setup and run scripts in terminals (PRD F4).
    ScriptRuns.shared.connect(store, terminals)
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
    let gitButtons = GitButtons(
      services: worktreeServices, store: store, terminals: terminals, guis: guis, chats: chats)
    _gitButtons = State(initialValue: gitButtons)
    automation.attach(
      store, terminals, driver: SessionDriver(store: store, terminals: terminals, guis: guis), gitButtons: gitButtons)
    // `wavi schedule` makes its tasks through the same 定时任务 service (PRD F24).
    dispatch.automation = automation
    var simulators = store.isPreview ? Simulators.preview() : Simulators.live(userData: AppProfile.dir)
    #if DEBUG
      if let check = SimulatorPanelCheck.simulatorsIfRequested() { simulators = check }
    #endif
    simulators.stopAllAtQuit()
    self.simulators = simulators
    let overlays = Overlays(launch: launch)
    overlays.keyWindow = { [weak windows] in windows?.keyWindow }
    _overlays = State(initialValue: overlays)
    NSApplication.shared.appearance = AppTheme.atLaunch(override: launch.appearance)
    AppIconStyle.stored().apply()
    NotificationClicks.install(overlays)
    Task.detached(priority: .background) { PastedImages.sweep() }
    // For as long as the app runs, not the main window: ⌘W closes the window (the Dock or a notification opens it
    // again), and a `.task` on it would end the daemon connection, the workspace load and the services' event loops.
    Task {
      await terminals.connect()
      await guis.connected()
      await terminals.attachHeld(store)
    }
    // A daemon started again after the last one died: GUI sessions' new agents run in it.
    terminals.onReconnected = { await guis.connected() }
    Task {
      await store.load()
      await dispatch.start()
    }
    Task { await worktreeServices.follow(store) }
    branchSync = BranchSync(store: store)
    branchSync.follow()
    Task { await automation.run(store, terminals) }
    Task { await gitButtons.autoArchiver?.follow() }
    SessionCardsWatch.start(store)
    // The menu bar's 任务 (PRD v1.371): jot a task from any app.
    if !store.isPreview {
      DispatchQueue.main.async { TaskMenuBar.install(store: store, guis: guis) }
    }
    ports.follow(store, terminals)
    delegate.terminals = terminals
    delegate.store = store
    delegate.windows = windows
    windows.forgetWindow = { [terminals] key in terminals.panel.forget(window: key) }
    TerminalFileInput.connect(store: store, terminals: terminals, chats: chats)
    #if DEBUG
      WindowSnapshot.scheduleIfRequested()
      WheelCheck.scheduleIfRequested()
      GlassMenuCheck.scheduleIfRequested()
      MoreBarCheck.scheduleIfRequested()
      InspectorBarCheck.scheduleIfRequested()
      TerminalLayoutCheck.scheduleIfRequested()
      KeyCheck.scheduleIfRequested(chats, session: launch.session ?? "cookie")
      PromptCheck.scheduleIfRequested(prompts, chats, session: launch.session ?? "cookie")
      PaletteCheck.scheduleIfRequested(chats, overlays)
      NewSessionCheck.scheduleIfRequested()
      SheetsCheck.scheduleIfRequested(store, windows, overlays)
      OverviewCheck.scheduleIfRequested(chats)
      TaskBoardCheck.scheduleIfRequested(store)
      GitHubBoardCheck.scheduleIfRequested(store)
      SettingsCheck.scheduleIfRequested(overlays, launch: launch)
      SettingsPanesCheck.scheduleIfRequested(overlays, terminals)
      UsageCheck.scheduleIfRequested(overlays)
      StatusCheck.scheduleIfRequested()
      ModelCheck.scheduleIfRequested(store, terminals)
      HookCheck.scheduleIfRequested(store, terminals)
      SignalCheck.scheduleIfRequested(terminals)
      LifecycleCheck.scheduleIfRequested(store, terminals, guis)
      StressCheck.scheduleIfRequested(store, terminals, chats)
      WalkCheck.scheduleIfRequested(store, terminals, guis, chats, prompts, windows, overlays)
      MenuCheck.scheduleIfRequested(store, terminals, guis, gitButtons)
      AppearanceCheck.scheduleIfRequested(store, terminals)
      SidebarCheck.scheduleIfRequested(store, worktreeServices, gitButtons, automation)
      SessionMetaCheck.scheduleIfRequested(store, worktreeServices) { view in
        AnyView(
          view.environment(terminals).environment(chats).environment(overlays).environment(prompts).environment(guis)
            .environment(WorktreeWatches()).environment(gitGraphs).environment(worktreeServices).environment(gitButtons)
            .environment(\.simulators, simulators).environment(store).environment(dispatch).environment(automation)
            .environment(ports).environment(windows).environment(BrowserPages.shared))
      }
      AttachmentsCheck.scheduleIfRequested(store, chats)
      RepoScriptsCheck.scheduleIfRequested(store, terminals)
      WindowsCheck.scheduleIfRequested(store, windows, worktreeServices, gitButtons, automation, terminals)
      GuiChatCheck.scheduleIfRequested()
      GitBoardsCheck.scheduleIfRequested(store, worktreeServices, gitButtons, automation, terminals, guis)
      FilesPanelCheck.scheduleIfRequested(store, terminals)
      GitPanelCheck.scheduleIfRequested(store, terminals, gitGraphs)
      GitActionsCheck.scheduleIfRequested(store, terminals, gitGraphs)
      PanelTerminalCheck.scheduleIfRequested(store, terminals)
      WorktreeCheck.scheduleIfRequested(store, terminals, overlays)
      SimulatorPanelCheck.scheduleIfRequested(terminals)
      GuiCheck.scheduleIfRequested(store, terminals, guis, chats, prompts)
      AutomationPhoneCheck.scheduleIfRequested(overlays, automation, store)
      AutomationFireCheck.scheduleIfRequested(automation, store, terminals, ports)
      RemoteWindowsCheck.scheduleIfRequested(store, automation, terminals, guis, gitButtons)
      GitButtonCheck.scheduleIfRequested(store, gitButtons)
      ArchiveCheck.scheduleIfRequested(store, gitButtons, overlays)
      DispatchCheck.scheduleIfRequested(store, terminals, chats, guis, dispatch) { view in
        AnyView(
          view.environment(terminals).environment(chats).environment(overlays).environment(prompts).environment(guis)
            .environment(WorktreeWatches()).environment(gitGraphs).environment(worktreeServices).environment(gitButtons)
            .environment(\.simulators, simulators).environment(store).environment(dispatch).environment(automation)
            .environment(ports).environment(windows).environment(BrowserPages.shared))
      }
      SplitCheck.scheduleIfRequested(store, terminals)
      WelcomeCheck.scheduleIfRequested(store)
      BrowserCheck.scheduleIfRequested(store, terminals)
      BrowserAgentCheck.scheduleIfRequested(store, terminals, dispatch, gitButtons)
      AcceptanceCheck.scheduleIfRequested(store, terminals, gitGraphs, chats)
    #endif
  }

  var body: some Scene {
    Window("Wavi", id: "main") {
      shared(MainWindow(store: store, windows: windows, launch: launch))
        // `restoreBounds`'s limits (src/main/windows.ts), and the frame kept between runs.
        .frame(minWidth: 960, minHeight: 600)
        .background(WindowFrameKeeper(enabled: !store.isPreview))
        .onAppear { automation.mainWindow(shown: true, store) }
        .onDisappear { automation.mainWindow(shown: false, store) }
    }
    .defaultSize(width: 1440, height: 900)
    // The frame comes back from window-state.json (WindowFrameKeeper), not from the system's window restoration.
    .restorationBehavior(.disabled)
    .windowToolbarStyle(.unified)
    .commands {
      QuitCommands(delegate: delegate)
      UpdateCommands()
      WindowMenus(overlays: overlays)
      OpenProjectCommands()
      SplitCommands()
    }
    // A secondary window: its frame comes back from workspace.json (WindowTracker), not the system's restoration.
    WindowGroup(id: SecondaryScene.id, for: String.self) { $key in
      if let key, windows.record(key) != nil {
        shared(MainWindow(store: store, windows: windows, key: key, launch: LaunchPreview()))
      }
    }
    .defaultSize(width: AppWindows.newSize.width, height: AppWindows.newSize.height)
    .restorationBehavior(.disabled)
    .windowToolbarStyle(.unified)
    // Its own File items (New Window, Close on ⌘W) would undo WindowMenus' File menu; windows open from Wavi's items.
    .commandsRemoved()
    SettingsScene()
      .environment(automation)
      .environment(store)
  }

  /// What every window's views read: the app's stores and services.
  private func shared(_ content: some View) -> some View {
    content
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
      .environment(automation)
      .environment(ports)
      .environment(windows)
      .environment(BrowserPages.shared)
  }
}
