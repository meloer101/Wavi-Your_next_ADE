import { join } from 'node:path'
import { app, BrowserWindow, ipcMain, protocol, session } from 'electron'
import { FILE_SCHEME } from '@shared/browser'
import { IPC } from '@shared/ipc'
import { registerActivityHandlers } from './activity'
import { registerAgentDetection } from './agents-installed'
import { registerInstructionFileHandlers } from './instruction-files'
import { registerBrowserHandlers } from './browser'
import { registerSimulatorHandlers } from './simulator'
import { registerUserName } from './user-name'
import { registerAppearanceEffects } from './appearance'
import { registerConfirmHandlers } from './confirm'
import { registerFileHandlers } from './files'
import { registerHookHandlers } from './hooks'
import { registerDispatchHandlers } from './dispatch'
import { guiSessionOwner, registerGuiHandlers } from './gui'
import { registerRemoteHandlers } from './remote'
import { registerScheduleHandlers } from './schedules'
import { registerTaskHandlers } from './tasks'
import { registerIssueWatchHandlers } from './issue-watch'
import { selectProfile } from './profile'
import { ptySessionOwner, registerPtyHandlers } from './pty'
import { installQuitGuard } from './quit'
import { installKeepAwake } from './keep-awake'
import { registerSettingsHandlers } from './settings'
import { registerLanguage } from './language'
import { registerUiHandlers } from './ui'
import { appVersion, registerUpdateHandlers } from './updates'
import { registerUsageStatsHandlers } from './usage-stats'
import { registerLiveRebuilds } from './live-rebuilds'
import { createMainWindow, getMainWindow, installAppMenu, showMainWindow, showSettings } from './windows'
import { registerTerminalSnapshots } from './terminal-snapshots'
import { registerWorkspaceStore } from './workspace-store'
import { registerWorktreeFileHandlers } from './worktree-files'
import { registerGitGraphHandlers } from './git-graph'
import { registerGitWorktreeHandlers } from './git-worktrees'
import { registerWorktreeCreateHandlers } from './worktree-create'
import { registerGitMergeHandlers } from './git-merge'
import { registerRepoScriptHandlers } from './repo-scripts'
import { registerArchiveHandlers } from './archive'
import { registerPrWriter } from './pr-writer'
import { registerShipHandlers } from './ship'
import { registerPullRequestHandlers } from './pull-requests'
import { registerGitHubBoardHandlers } from './github-board'
import { registerConflictRadarHandlers } from './conflict-radar'
import { registerSecondaryWindowHandlers } from './secondary-windows'
import { followSystemProxy, scutilDeps } from './system-proxy'
import { symbolImages } from './symbols'

// Before anything reads userData (the single-instance lock included): dev runs, e2e runs (TR_USER_DATA_DIR) and the
// installed app each get their own profile; the pre-rename "Terminal Reborn" profile moves to Wavi.
selectProfile()

// The built-in browser's `wavi-file:` pages (PRD F17 v1.300) need a standard, secure scheme so relative CSS / JS / images
// and ES modules load; it must be registered before the app is ready. Each worktree's partition serves it (browser/host.ts).
protocol.registerSchemesAsPrivileged([
  { scheme: FILE_SCHEME, privileges: { standard: true, secure: true, supportFetchAPI: true, corsEnabled: false, stream: true } }
])

// A stray bug must not take every agent down: log and keep running.
process.on('uncaughtException', (error) => console.error('[main] uncaughtException', error))
process.on('unhandledRejection', (reason) => console.error('[main] unhandledRejection', reason))

function registerAppHandlers(): void {
  ipcMain.on(IPC.appVersion, (event) => {
    event.returnValue = appVersion()
  })
  ipcMain.on(IPC.appSymbols, (event) => {
    event.returnValue = symbolImages()
  })
  ipcMain.on(IPC.uiOpenSettings, (event) => showSettings(BrowserWindow.fromWebContents(event.sender)))
}

// One instance per profile: a second launch brings the first one forward instead of competing for the terminals.
const gotLock = app.requestSingleInstanceLock()
if (!gotLock) {
  app.quit()
} else {
  app.on('second-instance', () => {
    if (app.isReady()) showMainWindow()
  })
  start()
}

function start(): void {
  void app.whenReady().then(boot)
}

// Packaged builds get the icon from build/icon.icns; `npm run dev` runs the stock Electron binary, so set it here.
function useAppIconInDev(): void {
  if (app.isPackaged || process.platform !== 'darwin') return
  app.dock?.setIcon(join(app.getAppPath(), 'build', 'icon.png'))
}

/** The window a session belongs to, terminal or GUI (PRD F21 dispatch and F22 remote route to it). */
const sessionOwner = (sessionId: string) => ptySessionOwner(sessionId) ?? guiSessionOwner(sessionId)

function boot(): void {
  // First: every terminal, agent and helper started from here on inherits the system proxy (PRD §6.18).
  followSystemProxy(process.env, scutilDeps((url) => session.defaultSession.resolveProxy(url)))
  useAppIconInDev()
  registerAppHandlers()
  registerActivityHandlers()
  registerAgentDetection()
  registerInstructionFileHandlers()
  registerUserName()
  registerWorkspaceStore()
  registerTerminalSnapshots()
  registerConfirmHandlers()
  registerSettingsHandlers()
  registerLanguage(installAppMenu)
  registerAppearanceEffects()
  registerFileHandlers()
  registerWorktreeFileHandlers()
  registerGitGraphHandlers()
  registerGitWorktreeHandlers()
  registerWorktreeCreateHandlers()
  registerGitMergeHandlers()
  registerRepoScriptHandlers()
  registerArchiveHandlers()
  registerPullRequestHandlers()
  registerGitHubBoardHandlers()
  registerPrWriter()
  registerShipHandlers()
  registerConflictRadarHandlers()
  registerBrowserHandlers()
  registerSimulatorHandlers()
  registerHookHandlers()
  registerUsageStatsHandlers()
  registerDispatchHandlers(sessionOwner)
  registerRemoteHandlers(sessionOwner, () => getMainWindow()?.webContents ?? null)
  registerPtyHandlers()
  registerGuiHandlers()
  registerScheduleHandlers()
  registerTaskHandlers()
  registerIssueWatchHandlers()
  registerUiHandlers()
  registerSecondaryWindowHandlers(showMainWindow, () => getMainWindow()?.webContents ?? null)
  registerUpdateHandlers()
  installAppMenu()
  installQuitGuard(getMainWindow)
  installKeepAwake()
  createMainWindow()
  registerLiveRebuilds()
  // Dock icon click: the close button only hid the window. With a secondary window in front, macOS brings that one.
  app.on('activate', () => {
    const main = getMainWindow()
    if (!main || !main.isVisible() || main.isMinimized()) showMainWindow()
  })
}

app.on('window-all-closed', () => {
  if (process.platform !== 'darwin') app.quit()
})
