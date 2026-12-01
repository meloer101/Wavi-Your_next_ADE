import { contextBridge, ipcRenderer, webUtils } from 'electron'
import { ARCHIVE_IPC } from '@shared/archive'
import { REVIEW_IPC } from '@shared/background-review'
import { PR_IPC } from '@shared/pull-requests'
import { GITHUB_BOARD_IPC } from '@shared/github-board'
import { SHIP_IPC } from '@shared/ship'
import { RADAR_IPC } from '@shared/conflict-radar'
import { DISPATCH_IPC } from '@shared/dispatch'
import { REMOTE_IPC } from '@shared/remote'
import { SCHEDULE_IPC } from '@shared/schedule'
import { TASK_IPC } from '@shared/task-board'
import { ISSUE_WATCH_IPC } from '@shared/issue-watch'
import { GUI_IPC, type GuiEvent } from '@shared/gui-chat'
import { SIM_PORT_MESSAGE, SIMULATOR_IPC } from '@shared/simulator'
import { IPC, isUpdateInfo, type PtyExit, type TerminalSnapshot, type TrApi } from '@shared/ipc'
import type { HostRestartedEvent } from '@shared/lifecycle'
import { isLang, type Lang } from '@shared/i18n'
import { isMenuCommand } from '@shared/shortcuts'
import { isSecondaryKey } from '@shared/window-layout'
import type { SessionId } from '@shared/types'
import { browserApi } from './browser'

// One ipcRenderer listener per channel, fanned out by session id. Per-session listeners
// would trip Node's MaxListeners warning once a dozen terminals are open.
class Fanout<T> {
  private readonly listeners = new Map<SessionId, Set<(payload: T) => void>>()

  add(sessionId: SessionId, listener: (payload: T) => void): () => void {
    let set = this.listeners.get(sessionId)
    if (!set) {
      set = new Set()
      this.listeners.set(sessionId, set)
    }
    set.add(listener)
    return () => {
      set.delete(listener)
      if (set.size === 0) this.listeners.delete(sessionId)
    }
  }

  emit(sessionId: SessionId, payload: T): void {
    for (const listener of this.listeners.get(sessionId) ?? []) listener(payload)
  }
}

const dataListeners = new Fanout<{ data: string; seq: number }>()
const exitListeners = new Fanout<PtyExit>()

ipcRenderer.on(IPC.ptyData, (_event, message: { sessionId: SessionId; data: string; seq: number }) => {
  dataListeners.emit(message.sessionId, message)
})
ipcRenderer.on(IPC.ptyExit, (_event, message: { sessionId: SessionId; exit: PtyExit }) => {
  exitListeners.emit(message.sessionId, message.exit)
})

/** The language main resolved for this window, read once before the page renders. */
function initialLanguage(): Lang {
  const lang: unknown = ipcRenderer.sendSync(IPC.appLanguage)
  return isLang(lang) ? lang : 'zh'
}

function listen<T>(channel: string, listener: (payload: T) => void): () => void {
  const handler = (_event: Electron.IpcRendererEvent, payload: T) => listener(payload)
  ipcRenderer.on(channel, handler)
  return () => {
    ipcRenderer.removeListener(channel, handler)
  }
}

// Several views watch the same root (the header's git button, Git, 文件): main stops only when the last one lets go.
const watched = new Map<string, number>()
const watchRoot = (root: string): void => {
  watched.set(root, (watched.get(root) ?? 0) + 1)
  // Sent every time (main ignores a repeat), so a watch main dropped comes back.
  ipcRenderer.send(IPC.worktreeWatch, root)
}
const unwatchRoot = (root: string): void => {
  const left = (watched.get(root) ?? 0) - 1
  if (left > 0) return void watched.set(root, left)
  watched.delete(root)
  ipcRenderer.send(IPC.worktreeUnwatch, root)
}

const api: TrApi = {
  platform: process.platform,
  // The same test as main/appearance.ts `nativeGlass` (getSystemVersion works in a sandboxed preload).
  liquidGlass: process.platform === 'darwin' && Number(process.getSystemVersion().split('.')[0]) >= 26,
  homeDir: process.env.HOME ?? '/',
  // The pty host's default (pty-host/env.ts resolveShell): an absolute $SHELL, else zsh.
  shellName: (process.env.SHELL?.startsWith('/') && process.env.SHELL.split('/').pop()) || 'zsh',
  pty: {
    spawn: (options) => ipcRenderer.invoke(IPC.ptySpawn, options),
    live: () => ipcRenderer.invoke(IPC.ptyLive),
    attach: (sessionId) => ipcRenderer.invoke(IPC.ptyAttach, sessionId),
    write: (sessionId, data) => ipcRenderer.send(IPC.ptyWrite, sessionId, data),
    resize: (sessionId, cols, rows) => ipcRenderer.send(IPC.ptyResize, sessionId, cols, rows),
    kill: (sessionId) => ipcRenderer.send(IPC.ptyKill, sessionId),
    ack: (sessionId, count) => ipcRenderer.send(IPC.ptyAck, sessionId, count),
    setVisible: (sessionId, visible) => ipcRenderer.send(IPC.ptyVisible, sessionId, visible),
    onData: (sessionId, listener) => dataListeners.add(sessionId, ({ data, seq }) => listener(data, seq)),
    onExit: (sessionId, listener) => exitListeners.add(sessionId, listener),
    onHostRestarted: (listener) => listen<HostRestartedEvent>(IPC.ptyHostRestarted, (event) => listener(event.sessionIds))
  },
  files: {
    pathForFile: (file) => webUtils.getPathForFile(file),
    saveTempImage: (data, extension) => ipcRenderer.invoke(IPC.filesSaveTempImage, data, extension),
    keepDroppedFile: (path) => ipcRenderer.invoke(IPC.filesKeepDropped, path)
  },
  ui: {
    pickFolder: () => ipcRenderer.invoke(IPC.uiPickFolder),
    pickFiles: (defaultPath) => ipcRenderer.invoke(IPC.uiPickFiles, defaultPath),
    setBadge: (count) => ipcRenderer.send(IPC.uiSetBadge, count),
    notify: (notification) => ipcRenderer.send(IPC.uiNotify, notification),
    onNotificationClick: (listener) => listen(IPC.uiNotificationClick, listener),
    openSettings: () => ipcRenderer.send(IPC.uiOpenSettings),
    onShowSettings: (listener) => listen(IPC.uiShowSettings, listener),
    onMenuCommand: (listener) => {
      const handler = (_event: Electron.IpcRendererEvent, command: unknown, windowKey: unknown) => {
        if (isMenuCommand(command)) listener(command, isSecondaryKey(windowKey) ? windowKey : undefined)
      }
      ipcRenderer.on(IPC.uiMenuCommand, handler)
      return () => {
        ipcRenderer.removeListener(IPC.uiMenuCommand, handler)
      }
    },
    focusWindow: (key) => ipcRenderer.send(IPC.uiWindowFocus, key),
    closeWindow: (key) => ipcRenderer.send(IPC.uiWindowClose, key),
    onWindowCloseRequest: (listener) => listen(IPC.uiWindowCloseRequest, (key: unknown) => {
      if (isSecondaryKey(key)) listener(key)
    }),
    onWindowState: (listener) => listen(IPC.uiWindowState, listener),
    onFullScreen: (listener) => listen(IPC.uiFullScreen, listener),
    confirm: (options) => ipcRenderer.invoke(IPC.uiConfirm, options),
    revealInFinder: (path) => ipcRenderer.send(IPC.uiRevealInFinder, path),
    copyImage: (path) => ipcRenderer.invoke(IPC.uiCopyImage, path),
    setImagePreviewOpen: (open) => ipcRenderer.send(IPC.uiSetImagePreviewOpen, open),
    onImageZoom: (listener) => listen(IPC.uiImageZoom, (action: unknown) => {
      if (action === 'in' || action === 'out' || action === 'fit') listener(action)
    })
  },
  agent: {
    onEvent: (listener) => listen(IPC.agentEvent, listener),
    onPrompt: (listener) => listen(IPC.agentPrompt, listener),
    onPromptResolved: (listener) => listen(IPC.agentPromptResolved, listener),
    respondPermission: (promptId, decision) => ipcRenderer.send(IPC.agentRespondPermission, promptId, decision),
    getHooksHealth: () => ipcRenderer.invoke(IPC.agentGetHooksHealth),
    onHooksHealth: (listener) => listen(IPC.agentHooksHealth, listener),
    onSessionHooks: (listener) => listen(IPC.agentSessionHooks, listener),
    getUsage: () => ipcRenderer.invoke(IPC.agentGetUsage),
    onUsage: (listener) => listen(IPC.agentUsage, listener),
    onUsageAlert: (listener) => listen(IPC.agentUsageAlert, listener),
    refreshUsage: (all) => ipcRenderer.send(IPC.agentRefreshUsage, all === true),
    getUsageAccounts: () => ipcRenderer.invoke(IPC.agentGetUsageAccounts),
    onUsageAccount: (listener) => listen(IPC.agentUsageAccount, listener),
    getContextHistory: (sessionId) => ipcRenderer.invoke(IPC.agentContextHistory, sessionId),
    getUsageShares: (vendor, since) => ipcRenderer.invoke(IPC.agentUsageShares, vendor, since),
    getUsageStats: () => ipcRenderer.invoke(IPC.agentGetUsageStats)
  },
  settings: {
    get: () => ipcRenderer.invoke(IPC.settingsGet),
    update: (patch) => ipcRenderer.invoke(IPC.settingsUpdate, patch),
    importTheme: () => ipcRenderer.invoke(IPC.settingsImportTheme),
    setBackgroundImage: (jpeg) => ipcRenderer.invoke(IPC.settingsSetBackgroundImage, jpeg),
    onChange: (listener) => listen(IPC.settingsChanged, listener),
    onSaveError: (listener) => listen(IPC.settingsSaveFailed, listener)
  },
  app: {
    version: String(ipcRenderer.sendSync(IPC.appVersion)),
    language: initialLanguage(),
    onLanguage: (listener) => listen(IPC.appLanguageChanged, (lang: unknown) => { if (isLang(lang)) listener(lang) }),
    checkForUpdates: () => ipcRenderer.invoke(IPC.appCheckForUpdates),
    pendingUpdate: async () => {
      const info: unknown = await ipcRenderer.invoke(IPC.appPendingUpdate)
      return isUpdateInfo(info) ? info : null
    },
    onUpdateAvailable: (listener) => listen(IPC.appUpdateAvailable, (info: unknown) => { if (isUpdateInfo(info)) listener(info) }),
    reportActivity: (summary) => ipcRenderer.send(IPC.appReportActivity, summary),
    keepTimers: (on) => ipcRenderer.send(IPC.appKeepTimers, on),
    detectAgents: () => ipcRenderer.invoke(IPC.appDetectAgents),
    agentVersions: () => ipcRenderer.invoke(IPC.appAgentVersions),
    userName: () => ipcRenderer.invoke(IPC.appUserName)
  },
  workspace: {
    loadSync: () => ipcRenderer.sendSync(IPC.workspaceLoad) as unknown,
    save: (data) => ipcRenderer.send(IPC.workspaceSave, data)
  },
  terminalSnapshots: {
    load: (sessionId) => ipcRenderer.invoke(IPC.terminalSnapshotLoad, sessionId) as Promise<TerminalSnapshot | null>,
    save: (sessionId, snapshot) => ipcRenderer.send(IPC.terminalSnapshotSave, sessionId, snapshot),
    remove: (sessionId) => ipcRenderer.send(IPC.terminalSnapshotRemove, sessionId)
  },
  worktree: {
    listDir: (root, dir) => ipcRenderer.invoke(IPC.worktreeListDir, root, dir),
    readFile: (root, path) => ipcRenderer.invoke(IPC.worktreeReadFile, root, path),
    gitStatus: (root) => ipcRenderer.invoke(IPC.worktreeGitStatus, root),
    lineMarks: (root, path) => ipcRenderer.invoke(IPC.worktreeLineMarks, root, path),
    listFiles: (root) => ipcRenderer.invoke(IPC.worktreeListFiles, root),
    resolveLinks: (root, paths) => ipcRenderer.invoke(IPC.worktreeResolveLinks, root, paths),
    open: (root, path) => ipcRenderer.invoke(IPC.worktreeOpen, root, path),
    reveal: (root, path) => ipcRenderer.send(IPC.worktreeReveal, root, path),
    watch: (root) => watchRoot(root),
    unwatch: (root) => unwatchRoot(root),
    onChanged: (listener) => listen(IPC.worktreeChanged, listener)
  },
  git: {
    available: () => ipcRenderer.invoke(IPC.gitAvailable),
    log: (request) => ipcRenderer.invoke(IPC.gitLog, request),
    signature: (root) => ipcRenderer.invoke(IPC.gitSignature, root),
    fetch: (root) => ipcRenderer.invoke(IPC.gitFetch, root),
    changes: (root, base) => ipcRenderer.invoke(IPC.gitChanges, root, base),
    fileDiff: (request) => ipcRenderer.invoke(IPC.gitFileDiff, request)
  },
  gitWorktrees: {
    list: (root, knownPaths, only) => ipcRenderer.invoke(IPC.gitWorktreesList, root, knownPaths, only),
    remove: (root, path, force, discard) => ipcRenderer.invoke(IPC.gitWorktreesRemove, root, path, force, discard),
    watch: (root) => ipcRenderer.send(IPC.gitWorktreesWatch, root),
    unwatch: (root) => ipcRenderer.send(IPC.gitWorktreesUnwatch, root),
    onChanged: (listener) => listen(IPC.gitWorktreesChanged, listener),
    newSessionInfo: (root) => ipcRenderer.invoke(IPC.gitWorktreesNewSessionInfo, root),
    create: (request) => ipcRenderer.invoke(IPC.gitWorktreesCreate, request),
    mergePrecheck: (root, worktree) => ipcRenderer.invoke(IPC.gitWorktreesMergePrecheck, root, worktree)
  },
  browser: browserApi,
  simulator: {
    list: () => ipcRenderer.invoke(SIMULATOR_IPC.list),
    show: (udid) => ipcRenderer.send(SIMULATOR_IPC.show, udid),
    hide: () => ipcRenderer.send(SIMULATOR_IPC.hide),
    touch: (touch) => ipcRenderer.send(SIMULATOR_IPC.touch, touch),
    scroll: (scroll) => ipcRenderer.send(SIMULATOR_IPC.scroll, scroll),
    key: (phase, usage) => ipcRenderer.send(SIMULATOR_IPC.key, phase, usage),
    home: () => ipcRenderer.send(SIMULATOR_IPC.home),
    rotate: () => ipcRenderer.send(SIMULATOR_IPC.rotate),
    repairInput: () => ipcRenderer.invoke(SIMULATOR_IPC.repairInput),
    openXcodeInAppStore: () => ipcRenderer.send(SIMULATOR_IPC.openXcodeInAppStore),
    onScreen: (listener) => listen(SIMULATOR_IPC.screen, listener)
  },
  schedules: {
    list: () => ipcRenderer.invoke(SCHEDULE_IPC.list),
    create: (draft, createdBy) => ipcRenderer.invoke(SCHEDULE_IPC.create, draft, createdBy),
    update: (id, draft) => ipcRenderer.invoke(SCHEDULE_IPC.update, id, draft),
    setEnabled: (id, enabled) => ipcRenderer.invoke(SCHEDULE_IPC.setEnabled, id, enabled),
    keep: (id) => ipcRenderer.invoke(SCHEDULE_IPC.keep, id),
    remove: (id) => ipcRenderer.invoke(SCHEDULE_IPC.remove, id),
    runNow: (id) => ipcRenderer.invoke(SCHEDULE_IPC.runNow, id),
    report: (id, run) => ipcRenderer.invoke(SCHEDULE_IPC.report, id, run),
    ready: () => ipcRenderer.send(SCHEDULE_IPC.ready),
    onChanged: (listener) => listen(SCHEDULE_IPC.changed, listener),
    onFire: (listener) => listen(SCHEDULE_IPC.fire, listener)
  },
  tasks: {
    list: () => ipcRenderer.invoke(TASK_IPC.list),
    create: (draft) => ipcRenderer.invoke(TASK_IPC.create, draft),
    update: (id, patch) => ipcRenderer.invoke(TASK_IPC.update, id, patch),
    remove: (id) => ipcRenderer.invoke(TASK_IPC.remove, id),
    restore: (snapshot) => ipcRenderer.invoke(TASK_IPC.restore, snapshot),
    onChanged: (listener) => listen(TASK_IPC.changed, listener)
  },
  issueWatch: {
    get: () => ipcRenderer.invoke(ISSUE_WATCH_IPC.get),
    saveProject: (projectId, draft) => ipcRenderer.invoke(ISSUE_WATCH_IPC.saveProject, projectId, draft),
    saveSettings: (settings) => ipcRenderer.invoke(ISSUE_WATCH_IPC.saveSettings, settings),
    checkNow: (projectId) => ipcRenderer.invoke(ISSUE_WATCH_IPC.checkNow, projectId),
    report: (report) => ipcRenderer.invoke(ISSUE_WATCH_IPC.report, report),
    accept: (request) => ipcRenderer.invoke(ISSUE_WATCH_IPC.accept, request),
    linked: (keys) => ipcRenderer.send(ISSUE_WATCH_IPC.linked, keys),
    ready: () => ipcRenderer.send(ISSUE_WATCH_IPC.ready),
    onChanged: (listener) => listen(ISSUE_WATCH_IPC.changed, listener),
    onFire: (listener) => listen(ISSUE_WATCH_IPC.fire, listener)
  },
  repoScripts: {
    get: (dir) => ipcRenderer.invoke(IPC.repoScriptsGet, dir),
    approve: (dir, name) => ipcRenderer.invoke(IPC.repoScriptsApprove, dir, name),
    run: (dir, name) => ipcRenderer.invoke(IPC.repoScriptsRun, dir, name),
    cancel: (dir) => ipcRenderer.invoke(IPC.repoScriptsCancel, dir)
  },
  review: {
    start: (request) => ipcRenderer.invoke(REVIEW_IPC.start, request),
    cancel: (root) => ipcRenderer.send(REVIEW_IPC.cancel, root),
    turnStarted: (root) => ipcRenderer.send(REVIEW_IPC.turnStarted, root),
    turnEnded: (root, agent) => ipcRenderer.send(REVIEW_IPC.turnEnded, root, agent),
    latest: (root) => ipcRenderer.invoke(REVIEW_IPC.latest, root),
    dismiss: (root, keys, undo = false) => ipcRenderer.send(REVIEW_IPC.dismiss, root, keys, undo),
    onStatus: (listener) => listen(REVIEW_IPC.status, listener)
  },
  archive: {
    capture: (root, worktree, id) => ipcRenderer.invoke(ARCHIVE_IPC.capture, root, worktree, id),
    restore: (request) => ipcRenderer.invoke(ARCHIVE_IPC.restore, request)
  },
  pr: {
    gh: () => ipcRenderer.invoke(PR_IPC.gh),
    onGh: (listener) => listen(PR_IPC.ghChanged, listener),
    watch: (targets) => ipcRenderer.send(PR_IPC.watch, targets),
    refresh: (worktree) => ipcRenderer.send(PR_IPC.refresh, worktree),
    statuses: () => ipcRenderer.invoke(PR_IPC.statuses),
    onStatus: (listener) => listen(PR_IPC.status, listener),
    create: (request) => ipcRenderer.invoke(PR_IPC.create, request),
    draft: (target) => ipcRenderer.invoke(PR_IPC.draft, target),
    commit: (request) => ipcRenderer.invoke(PR_IPC.commit, request),
    push: (target) => ipcRenderer.invoke(PR_IPC.push, target),
    write: (request) => ipcRenderer.invoke(PR_IPC.write, request),
    cancelWrite: (worktree) => ipcRenderer.send(PR_IPC.cancelWrite, worktree),
    failure: (worktree) => ipcRenderer.invoke(PR_IPC.failure, worktree),
    merge: (request) => ipcRenderer.invoke(PR_IPC.merge, request),
    cancelMerge: (target) => ipcRenderer.invoke(PR_IPC.cancelMerge, target)
  },
  githubBoard: {
    list: (request) => ipcRenderer.invoke(GITHUB_BOARD_IPC.list, request),
    detail: (request) => ipcRenderer.invoke(GITHUB_BOARD_IPC.detail, request),
    prStart: (request) => ipcRenderer.invoke(GITHUB_BOARD_IPC.prStart, request)
  },
  ship: {
    preflight: (target) => ipcRenderer.invoke(SHIP_IPC.preflight, target),
    handoff: (request) => ipcRenderer.invoke(SHIP_IPC.handoff, request),
    readHandoff: (request) => ipcRenderer.invoke(SHIP_IPC.readHandoff, request),
    shipToMain: (request) => ipcRenderer.invoke(SHIP_IPC.shipToMain, request),
    pushBase: (target) => ipcRenderer.invoke(SHIP_IPC.pushBase, target),
    prepush: (request) => ipcRenderer.invoke(SHIP_IPC.prepush, request),
    diffSince: (request) => ipcRenderer.invoke(SHIP_IPC.diffSince, request),
    diffSinceWithCut: (request) => ipcRenderer.invoke(SHIP_IPC.diffSinceWithCut, request),
    discardSince: (request) => ipcRenderer.invoke(SHIP_IPC.discardSince, request),
    risks: (target) => ipcRenderer.invoke(SHIP_IPC.risks, target),
    baseFailing: (target) => ipcRenderer.invoke(SHIP_IPC.baseFailing, target),
    sync: (request) => ipcRenderer.invoke(SHIP_IPC.sync, request),
    pull: (request) => ipcRenderer.invoke(SHIP_IPC.pull, request),
    pullBase: (request) => ipcRenderer.invoke(SHIP_IPC.pullBase, request),
    uncommit: (request) => ipcRenderer.invoke(SHIP_IPC.uncommit, request),
    operation: (request) => ipcRenderer.invoke(SHIP_IPC.operation, request)
  },
  radar: {
    watch: (targets) => ipcRenderer.send(RADAR_IPC.watch, targets),
    reports: () => ipcRenderer.invoke(RADAR_IPC.reports),
    onReport: (listener) => listen(RADAR_IPC.report, listener)
  },
  dispatch: {
    onRequest: (listener) => listen(DISPATCH_IPC.request, listener),
    reply: (callId, result) => ipcRenderer.send(DISPATCH_IPC.reply, callId, result),
    deliver: (request) => ipcRenderer.invoke(DISPATCH_IPC.deliver, request),
    leaderCheck: () => ipcRenderer.invoke(DISPATCH_IPC.leaderCheck)
  },
  gui: {
    open: (launch) => ipcRenderer.invoke(GUI_IPC.open, launch),
    send: (sessionId, message) => ipcRenderer.invoke(GUI_IPC.send, sessionId, message),
    answer: (sessionId, answer) => ipcRenderer.invoke(GUI_IPC.answer, sessionId, answer),
    interrupt: (sessionId) => ipcRenderer.invoke(GUI_IPC.interrupt, sessionId),
    stopTask: (sessionId, taskId) => ipcRenderer.invoke(GUI_IPC.stopTask, sessionId, taskId),
    setConfig: (sessionId, optionId, value) => ipcRenderer.invoke(GUI_IPC.setConfig, sessionId, optionId, value),
    editQueued: (sessionId, queuedId, text) => ipcRenderer.invoke(GUI_IPC.editQueued, sessionId, queuedId, text),
    edit: (sessionId, messageId, text) => ipcRenderer.invoke(GUI_IPC.edit, sessionId, messageId, text),
    rewindInfo: (sessionId, messageId) => ipcRenderer.invoke(GUI_IPC.rewindInfo, sessionId, messageId),
    rewind: (sessionId, messageId, scope) => ipcRenderer.invoke(GUI_IPC.rewind, sessionId, messageId, scope),
    branches: (sessionId) => ipcRenderer.invoke(GUI_IPC.branches, sessionId),
    stop: (sessionId) => ipcRenderer.invoke(GUI_IPC.stop, sessionId),
    live: () => ipcRenderer.invoke(GUI_IPC.live),
    models: (agent) => ipcRenderer.invoke(GUI_IPC.models, agent),
    onEvents: (listener) => listen<{ sessionId: SessionId; events: GuiEvent[] }>(GUI_IPC.events, (m) => listener(m.sessionId, m.events))
  },
  remote: {
    status: () => ipcRenderer.invoke(REMOTE_IPC.getStatus),
    newCode: () => ipcRenderer.invoke(REMOTE_IPC.newCode),
    closePairing: () => ipcRenderer.send(REMOTE_IPC.closePairing),
    revoke: (deviceId) => ipcRenderer.invoke(REMOTE_IPC.revoke, deviceId),
    onStatus: (listener) => listen(REMOTE_IPC.status, listener),
    publishSessions: (list) => ipcRenderer.send(REMOTE_IPC.sessions, list),
    onRequest: (listener) => listen(REMOTE_IPC.request, listener),
    reply: (callId, result) => ipcRenderer.send(REMOTE_IPC.reply, callId, result)
  }
}

contextBridge.exposeInMainWorld('tr', api)

// The simulator's frame port (SimulatorApi.show): a MessagePort cannot cross contextBridge, so it goes to the page's
// own world with window.postMessage, Electron's documented route; the page takes it when the data is SIM_PORT_MESSAGE.
ipcRenderer.on(SIMULATOR_IPC.port, (event) => window.postMessage(SIM_PORT_MESSAGE, '*', event.ports))
