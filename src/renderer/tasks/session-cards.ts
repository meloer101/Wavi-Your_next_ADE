// An agent session made outside the task board gets a root card bound to it, and the card's title follows the
// session's (PRD F9 v1.278 侧栏的会话). Also the queue every automatic card change goes through, so a session closed
// right after it was added has its card bound before the cleanup (actions.ts) looks for it.
import { TASK_LIMITS, taskDepth, type Task, type TaskDraft } from '@shared/task-board'
import type { Session, SessionId } from '@shared/types'
import { projectOfSession, removedSessionIds, type WorkspaceData } from '../state/workspace-model'
import { useWorkspace } from '../state/workspace'
import { boundCardOf } from './selection'

let queue: Promise<void> = Promise.resolve()

/** Runs card changes one after another; a failure is logged and does not stop the ones behind it. */
export const inTurn = (work: () => Promise<void>): Promise<void> => (queue = queue.then(work).catch((error: unknown) => console.error('[tasks] a card change failed:', error)))

/** Sessions that are bound to a card of their own (a card's leader) or get theirs from `wavi run`. */
const ownCard = new Set<SessionId>()

/** Called before such a session is added to the workspace, so that no root card is made for it. */
export function expectOwnCard(sessionId: SessionId): void {
  ownCard.add(sessionId)
}

/** The session was not added after all. */
export function forgetOwnCard(sessionId: SessionId): void {
  ownCard.delete(sessionId)
}

/** Whether a session just added to the workspace gets a root card. */
export function wantsCard(
  session: Pick<Session, 'id' | 'kind' | 'script'>,
  ctx: { leaderSessions?: WorkspaceData['leaderSessions']; ownCard: ReadonlySet<SessionId> }
): boolean {
  if (session.kind === 'shell' || session.script !== undefined) return false
  if (Object.values(ctx.leaderSessions ?? {}).includes(session.id)) return false
  return !ctx.ownCard.has(session.id)
}

/** A session's title or task as a card holds it. */
const cardTitle = (title: string): string => title.trim().slice(0, TASK_LIMITS.title).trim()

/**
 * The card under the caller's for a `wavi run` without `--task`; null when the caller has no card, or its card is too
 * deep to have one below it.
 */
export function planSubCard(tasks: readonly Task[], callerId: SessionId, child: { title: string; task: string }): TaskDraft | null {
  const parent = boundCardOf(tasks, callerId)
  if (!parent || taskDepth(tasks, parent.id) + 1 > TASK_LIMITS.maxDepth) return null
  return { projectId: parent.projectId, parentId: parent.id, title: cardTitle(child.title), body: child.task.slice(0, TASK_LIMITS.body), createdBy: callerId, followsSession: true }
}

type TasksApi = Pick<Window['tr']['tasks'], 'list' | 'create' | 'update' | 'remove'>

/** A root card as it is made for a session. */
const rootDraft = (projectId: string, title: string, sessionId: SessionId): TaskDraft => ({ projectId, title, createdBy: 'user', sessionId, followsSession: true })

async function paste(tasks: TasksApi, draft: TaskDraft): Promise<void> {
  if (!(await tasks.create(draft))) console.warn('[tasks] no card for session', draft.sessionId)
}

/** An empty GUI session was pointed at another project (`retargetSession`): its card goes with it. */
async function move(tasks: TasksApi, sessionId: SessionId, projectId: string, from: string, to: string): Promise<void> {
  const all = await tasks.list()
  const card = boundCardOf(all, sessionId)
  // Only a card as it was made: one with cards below it stays where it is.
  if (!card?.followsSession || card.parentId !== undefined || all.some((t) => t.parentId === card.id)) return
  const title = card.title === cardTitle(from) ? cardTitle(to) : card.title
  // The old one first: a session is bound to one card.
  await tasks.remove(card.id)
  if (!(await tasks.create({ ...rootDraft(projectId, title, sessionId), body: card.body }))) {
    console.warn('[tasks] the card of session', sessionId, 'could not move to its project')
  }
}

async function retitle(tasks: TasksApi, sessionId: SessionId, from: string, to: string): Promise<void> {
  const card = boundCardOf(await tasks.list(), sessionId)
  // Only cards made for their session. A title the user typed on one no longer equals the session's, and stays.
  const title = cardTitle(to)
  if (card?.followsSession && title !== '' && title !== card.title && card.title === cardTitle(from)) await tasks.update(card.id, { title })
}

/** Whether no session was added or removed, renamed or moved: status changes are frequent and need nothing here. */
function sameCards(next: readonly Session[], prev: readonly Session[]): boolean {
  return (
    next.length === prev.length &&
    next.every((s, i) => {
      const was = prev[i]!
      return s === was || (s.id === was.id && s.title === was.title && s.worktreeId === was.worktreeId)
    })
  )
}

/**
 * Watches the workspace for sessions added, renamed or moved to another project. Subscribing starts after the saved
 * workspace is in the store (it is restored when the store is made), so restored sessions get no card.
 */
export function startSessionCards(
  store: Pick<typeof useWorkspace, 'subscribe'> = useWorkspace,
  tasks: () => TasksApi = () => window.tr.tasks
): () => void {
  return store.subscribe((state, prev) => {
    if (state.sessions === prev.sessions || sameCards(state.sessions, prev.sessions)) return
    for (const id of removedSessionIds(prev, state)) {
      const session = state.sessions.find((s) => s.id === id)
      const projectId = projectOfSession(state, id)
      if (!session || projectId === null || !wantsCard(session, { leaderSessions: state.leaderSessions, ownCard })) continue
      void inTurn(() => paste(tasks(), rootDraft(projectId, cardTitle(session.title), id)))
    }
    const before = new Map(prev.sessions.map((s) => [s.id, s]))
    for (const session of state.sessions) {
      const was = before.get(session.id)
      if (!was || (was.title === session.title && was.worktreeId === session.worktreeId)) continue
      const projectId = projectOfSession(state, session.id)
      if (projectId !== null && projectId !== projectOfSession(prev, session.id)) void inTurn(() => move(tasks(), session.id, projectId, was.title, session.title))
      else if (was.title !== session.title) void inTurn(() => retitle(tasks(), session.id, was.title, session.title))
    }
  })
}
