// What 创建 does (PRD F4 · L1): the sheet closes at once and the session appears in the sidebar right away (starting).
// For a new worktree, main fetches, adds the worktree and copies the `.worktreeinclude` files in the background; the
// session's terminal is held until the folder exists, and a failure is reported on the session itself. With 准备 on,
// the repository's setup script (`.tr/settings.toml`) is approved next and runs in that terminal before the agent.
import { create } from 'zustand'
import { defineMessages, pick } from '@shared/i18n'
import type { Workdir, WorktreeCreateRequest } from '@shared/new-session'
import type { AgentKind, ProjectId, SessionId, SessionUi } from '@shared/types'
import { reportLaunchIssue } from '../lifecycle/launch-issues'
import { prepareSetup } from '../scripts/setup-runs'
import { useWorkspace } from '../state/workspace'
import { createFailureText, type CreatePlan } from './model'

const M = defineMessages({
  zh: { failed: (message: string) => `没能创建 worktree：${message}` },
  en: { failed: (message: string) => `Couldn't create the worktree: ${message}` }
})

/** Sessions whose worktree is being created, or could not be (their terminal must not start). Not persisted. */
export const useWorktreeCreations = create<{ held: Record<SessionId, 'creating' | 'failed' | undefined> }>(() => ({ held: {} }))

/** Holds a session's terminal until its worktree exists (createWorktreeFor releases it). */
export const holdForWorktree = (sessionId: SessionId): void => setHeld(sessionId, 'creating')

function setHeld(sessionId: SessionId, state: 'creating' | 'failed' | undefined): void {
  useWorktreeCreations.setState((s) => ({ held: { ...s.held, [sessionId]: state } }))
}

function fail(sessionId: SessionId, kind: AgentKind, message: string): void {
  setHeld(sessionId, 'failed')
  reportLaunchIssue(sessionId, { kind: 'worktree-failed', message })
  useWorkspace.getState().patchSession(sessionId, { status: 'error', currentAction: pick(M).failed(message), ...(kind === 'shell' ? {} : { phase: 'exited' as const }) })
}

/**
 * Carries out a plan from the sheet and selects the new session. `ui`: the 界面 it gets (PRD F23); `uiForced` when
 * that is CLI only because the agent has no GUI (not remembered).
 */
export function runCreatePlan(
  projectId: ProjectId,
  plan: CreatePlan,
  kind: AgentKind,
  workdir: Workdir,
  repo: boolean,
  ui: SessionUi = 'cli',
  uiForced = false
): SessionId | null {
  const workspace = useWorkspace.getState()
  if (repo) workspace.rememberWorkdir(projectId, workdir)
  workspace.rememberAgent(projectId, kind)
  if (kind !== 'shell') workspace.rememberUi(projectId, ui, uiForced)

  if (plan.type === 'current') {
    const id = workspace.addSession(projectId, kind, ui)
    if (id) useWorkspace.getState().setActiveSession(id)
    return id
  }
  if (plan.type === 'existing') return workspace.addSessionInWorktree(projectId, { path: plan.path, branch: plan.branch }, kind, ui)

  const { request } = plan
  const id = workspace.addSessionInWorktree(projectId, { path: plan.path, branch: request.branch, baseBranch: request.base }, kind, ui)
  if (!id) return null
  void createWorktreeFor(id, kind, request)
  return id
}

/**
 * Creates the worktree a just-added session waits for (its terminal is held meanwhile), then runs the setup script
 * when 准备 is on. Resolves to whether the folder is there; a failure is reported on the session itself.
 */
export function createWorktreeFor(id: SessionId, kind: AgentKind, request: WorktreeCreateRequest): Promise<boolean> {
  setHeld(id, 'creating')
  return window.tr.gitWorktrees
    .create(request)
    .then(async (result) => {
      if (!result.ok) {
        fail(id, kind, createFailureText(result))
        return false
      }
      if (request.prepare) await prepareSetup(id, result.path)
      setHeld(id, undefined)
      return true
    })
    .catch((error: unknown) => {
      fail(id, kind, error instanceof Error ? error.message : String(error))
      return false
    })
}

/** Resolves once the session waits for no worktree (at once when it never did): false when that worktree failed. */
export function whenWorktreeReady(sessionId: SessionId): Promise<boolean> {
  const settled = (): boolean | undefined => {
    const held = useWorktreeCreations.getState().held[sessionId]
    return held === 'creating' ? undefined : held !== 'failed'
  }
  const now = settled()
  if (now !== undefined) return Promise.resolve(now)
  return new Promise((resolve) => {
    const unsubscribe = useWorktreeCreations.subscribe(() => {
      const next = settled()
      if (next === undefined) return
      unsubscribe()
      resolve(next)
    })
  })
}

/**
 * Sessions whose terminal starts now even though nothing shows it (a dispatched or scheduled session: its prompt has to
 * reach it, on screen or not). Not persisted.
 */
export const useEagerStarts = create<{ ids: Record<SessionId, true | undefined> }>(() => ({ ids: {} }))

export function startEagerly(id: SessionId): void {
  useEagerStarts.setState((s) => ({ ids: { ...s.ids, [id]: true } }))
}
