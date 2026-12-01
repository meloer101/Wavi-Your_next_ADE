// 手机远程 in the window (PRD F22): while 允许手机连接 is on, tells main about its sessions whenever they change, and
// carries out what main forwards from the phone. Started once by the shell.
import type { SubagentInfo } from '@shared/agent-events'
import type { TeamState } from '@shared/agent-team'
import type { WorkflowRun } from '@shared/workflow-run'
import { DEFAULT_SETTINGS } from '@shared/settings'
import { useGuiSessions } from '../gui/store'
import type { GitStepId } from '@shared/git-button'
import { defineMessages, pick } from '@shared/i18n'
import { useGitRuns } from '../git-actions/runs'
import { agentLabel } from '../panels/merge/model'
import { usePullRequests } from '../pull-requests/store'
import { sideItemsOf } from '../sidebar/model'
import { useSessionMeta } from '../session-meta/store'
import { sessionSettings } from '../session-settings'
import { useWorkspace } from '../state/workspace'
import { handleRemoteCommand } from './handler'
import { remoteSessions, remoteUsage, sessionUsageVendor, type RunningExit } from './model'

/** Status lines change several times a second while agents run; the phone list does not need every one. */
const PUBLISH_MS = 300
/** The git steps the phone shows as an exit in progress; 提交, 拉取 and the rest stay off it until it learns them. */
function exitKind(step: GitStepId, worktree: string): RunningExit['kind'] | null {
  if (step === 'merge') return 'main'
  if (step === 'pr' || step === 'push-base') return step
  const pr = usePullRequests.getState().byWorktree[worktree]?.pr
  return step === 'push' && (pr?.state === 'open' || pr?.state === 'draft') ? 'push-pr' : null
}

const M = defineMessages({
  zh: { main: '合并', pr: '创建 PR', 'push-pr': '推送', 'push-base': '推送' },
  en: { main: 'Merge', pr: 'Create PR', 'push-pr': 'Push', 'push-base': 'Push' }
})

function runningExits(): Record<string, RunningExit> {
  const { worktrees, sessions } = useWorkspace.getState()
  const out: Record<string, RunningExit> = {}
  for (const [path, step] of Object.entries(useGitRuns.getState().running)) {
    const kind = exitKind(step, path)
    const ids = new Set(worktrees.filter((w) => w.path === path).map((w) => w.id))
    const agent = sessions.find((s) => ids.has(s.worktreeId) && s.kind !== 'shell')
    if (kind) out[path] = { kind, label: pick(M)[kind], agent: agent ? agentLabel(agent.kind) : '' }
  }
  return out
}

let started = false

/** Each session's subagents, workflow runs and team as the sidebar draws them (`sideItemsOf`), for the phone's groups. */
function memberLines(sessions: ReturnType<typeof useWorkspace.getState>['sessions'], bySession: ReturnType<typeof useSessionMeta.getState>['bySession']) {
  const subagents: Record<string, SubagentInfo[]> = {}
  const runs: Record<string, WorkflowRun[]> = {}
  const teams: Record<string, TeamState> = {}
  for (const [id, m] of Object.entries(bySession)) {
    if (m.subagents) subagents[id] = m.subagents
    if (m.workflows) runs[id] = m.workflows
    if (m.team) teams[id] = m.team
  }
  return sideItemsOf({ sessions, subagents, runs, teams })
}

export function startRemoteBridge(): () => void {
  if (started) return () => {}
  started = true
  let enabled = DEFAULT_SETTINGS.remote.enabled
  let last = ''
  let timer: number | null = null
  // How each worktree's last exit ended, for the phone's 45J: the line the git button said; a new run clears it.
  const endings: Record<string, string> = {}
  const publish = () => {
    if (!enabled || timer !== null) return
    timer = window.setTimeout(() => {
      timer = null
      const meta = useSessionMeta.getState()
      const workspace = useWorkspace.getState()
      const list = remoteSessions(workspace, { ships: runningExits(), endings }, sessionSettings, (s) => meta.bySession[s.id]?.checks, (s) => meta.bySession[s.id]?.context, (s) => sessionUsageVendor(s, meta.bySession[s.id]), memberLines(workspace.sessions, meta.bySession))
      // The vendors' plan windows for the phone's context sheet (PRD F22 v1.230 ④).
      const usage = remoteUsage(meta.usage, meta.accounts, Date.now())
      if (usage.length > 0) list.usage = usage
      const text = JSON.stringify(list)
      if (text === last) return
      last = text
      window.tr.remote.publishSessions(list)
    }, PUBLISH_MS)
  }
  const setEnabled = (on: boolean) => {
    enabled = on
    last = ''
    publish()
  }
  void window.tr.settings.get().then((s) => setEnabled(s.remote.enabled))
  const offSettings = window.tr.settings.onChange((s) => {
    if (s.remote.enabled !== enabled) setEnabled(s.remote.enabled)
  })
  const offStore = useWorkspace.subscribe(publish)
  // A GUI session's pickers change in its own store (the phone's 会话设置, Figma 64B).
  const offGui = useGuiSessions.subscribe((state, before) => {
    if (Object.keys(state.states).some((id) => state.states[id]?.config !== before.states[id]?.config)) publish()
  })
  // What a terminal agent reports of its model, effort and permission (hooks, statusLine), what it ran this turn
  // (看板 · 进度's checks line, PRD F22 v1.229 ②), its context window, and the plan usage (the phone's context sheet, v1.230 ④).
  const offMeta = useSessionMeta.subscribe((state, before) => {
    if (state.usage !== before.usage || state.accounts !== before.accounts) return publish()
    const changed = (id: string, key: 'settings' | 'checks' | 'context' | 'plan' | 'agent' | 'subagents' | 'workflows' | 'team') => state.bySession[id]?.[key] !== before.bySession[id]?.[key]
    if (Object.keys(state.bySession).some((id) => changed(id, 'settings') || changed(id, 'checks') || changed(id, 'context') || changed(id, 'plan') || changed(id, 'agent') || changed(id, 'subagents') || changed(id, 'workflows') || changed(id, 'team'))) publish()
  })
  // An exit under way and how it ended show on the phone (Figma 45J).
  const offRuns = useGitRuns.subscribe((state, before) => {
    for (const path of Object.keys(state.running)) if (!before.running[path]) delete endings[path]
    for (const [path, step] of Object.entries(before.running)) {
      const toast = state.toasts[path]
      if (!state.running[path] && exitKind(step, path) && toast) endings[path] = [toast.text, toast.detail].filter(Boolean).join(' · ')
    }
    if (state.running !== before.running) publish()
  })
  const offRequests = window.tr.remote.onRequest((request) => {
    void handleRemoteCommand(request.command).then((result) => window.tr.remote.reply(request.callId, result))
  })
  return () => {
    started = false
    if (timer !== null) window.clearTimeout(timer)
    offSettings()
    offStore()
    offGui()
    offMeta()
    offRuns()
    offRequests()
  }
}
