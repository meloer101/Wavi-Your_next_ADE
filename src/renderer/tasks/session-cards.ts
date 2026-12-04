// An agent session made outside the task board gets a root card bound to it, and the card's title follows the
// session's (PRD F9 v1.276 侧栏的会话). Also the queue every automatic card change goes through, so a session closed
// right after it was added has its card bound before the cleanup (actions.ts) looks for it.
import { TASK_LIMITS, taskDepth, type Task, type TaskDraft } from '@shared/task-board'
import type { Session, SessionId } from '@shared/types'
import { boundCardOf } from '../dispatch/task-commands'
import { projectOfSession, removedSessionIds, type WorkspaceData } from '../state/workspace-model'
import { useWorkspace } from '../state/workspace'

let queue: Promise<void> = Promise.resolve()

/** Runs card changes one after another; a failure is logged and does not stop the ones behind it. */
export const inTurn = (work: () => Promise<void>): Promise<void> => (queue = queue.then(work).catch((error: unknown) => console.error('[tasks] a card change failed:', error)))

/** Sessions that are bound to a card of their own (a card's leader) or get theirs from `wavi run`. */
const ownCard = new Set<SessionId>()

/** Called before such a session is added to the workspace, so that no root card is made for it. */
export function expectOwnCard(sessionId: SessionId): void {
  ownCard.add(sessionId)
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
  return { projectId: parent.projectId, parentId: parent.id, title: cardTitle(child.title), body: child.task.slice(0, TASK_LIMITS.body), createdBy: callerId }
}

type TasksApi = Pick<Window['tr']['tasks'], 'list' | 'create' | 'update' | 'remove'>

async function paste(tasks: TasksApi, draft: TaskDraft, sessionId: SessionId): Promise<void> {
  const card = await tasks.create(draft)
  if (!card) return console.warn('[tasks] no card for session', sessionId)
  // Unbound, it would sit on the board as a task nobody started.
  if (!(await tasks.update(card.id, { sessionId }))) await tasks.remove(card.id)
}

/** An empty GUI session was pointed at another project (`retargetSession`): its card goes with it. */
async function move(tasks: TasksApi, sessionId: SessionId, projectId: string, from: string, to: string): Promise<void> {
  const all = await tasks.list()
  const card = boundCardOf(all, sessionId)
  // Only a card as it was pasted: one with cards below it stays where it is.
  if (!card || card.createdBy !== 'user' || card.parentId !== undefined || all.some((t) => t.parentId === card.id)) return
  const title = card.title === cardTitle(from) ? cardTitle(to) : card.title
  const next = await tasks.create({ projectId, title, body: card.body, createdBy: 'user' })
  if (!next) return console.warn('[tasks] the card of session', sessionId, 'could not move to its project')
  await tasks.remove(card.id)
  await tasks.update(next.id, { sessionId })
}

async function retitle(tasks: TasksApi, sessionId: SessionId, from: string, to: string): Promise<void> {
  const card = boundCardOf(await tasks.list(), sessionId)
  // A title the user typed on the card is theirs: it no longer equals the session's, and stays.
  const title = cardTitle(to)
  if (card && title !== '' && title !== card.title && card.title === cardTitle(from)) await tasks.update(card.id, { title })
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
    if (state.sessions === prev.sessions) return
    for (const id of removedSessionIds(prev, state)) {
      const session = state.sessions.find((s) => s.id === id)
      const projectId = projectOfSession(state, id)
      if (!session || projectId === null || !wantsCard(session, { leaderSessions: state.leaderSessions, ownCard })) continue
      void inTurn(() => paste(tasks(), { projectId, title: cardTitle(session.title), createdBy: 'user' }, id))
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
