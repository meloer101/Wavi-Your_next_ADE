// 合并后自动归档, wired (auto-archive-model.ts has the rules): the PR poll, 推送 of the base, the worktree's sessions and
// git button runs drive it; the state is read fresh before anything is archived, and archiving is the existing 归档
// (archive/actions.ts) as the phone runs it — an archive script still waiting for its approval stops it. Once per
// window.
import { defineMessages, pick } from '@shared/i18n'
import { archiveTargetFor, archiveWorktree } from '../archive/actions'
import { gitPlace, readGit } from '../git-actions/facts'
import { gitRunning, showToast, useGitRuns } from '../git-actions/runs'
import { useWorkspace } from '../state/workspace'
import { createAutoArchiver, type AutoArchiveView } from './auto-archive-model'
import { usePullRequests } from './store'

const M = defineMessages({
  zh: { noWorktree: '找不到这个 worktree' },
  en: { noWorktree: 'Can’t find this worktree' }
})

let started = false

export function startAutoArchive(): () => void {
  if (started) return () => {}
  started = true
  let on: boolean | null = null

  const record = (worktree: string) => useWorkspace.getState().worktrees.find((w) => w.path === worktree && !w.archived)

  const view = (worktree: string): AutoArchiveView => {
    const state = useWorkspace.getState()
    const w = record(worktree)
    const ids = new Set(state.worktrees.filter((x) => x.path === worktree && !x.archived).map((x) => x.id))
    return {
      on,
      present: w !== undefined,
      isMain: w?.isMain === true,
      sessions: state.sessions.filter((s) => ids.has(s.worktreeId)),
      running: gitRunning(worktree)
    }
  }

  const archiver = createAutoArchiver({
    view,
    readState: async (worktree) => {
      const place = gitPlace(worktree)
      return place ? ((await readGit(place))?.state ?? null) : null
    },
    archive: async (worktree) => {
      const w = record(worktree)
      const target = w ? archiveTargetFor(w.id) : null
      if (!target) return { ok: false, message: pick(M).noWorktree }
      // Nobody may be at the Mac: an archive script not yet approved stops here, as on the phone; a failing one does not.
      const outcome = await archiveWorktree(target, { unattended: true, ignoreScriptFailure: true })
      return outcome.ok ? { ok: true } : { ok: false, message: outcome.message }
    },
    say: (worktree, text) => showToast(worktree, { ok: false, text, detail: null }),
    now: () => Date.now(),
    later: (run, ms) => {
      const timer = setTimeout(run, ms)
      return () => clearTimeout(timer)
    }
  })

  const offSettings = window.tr.settings.onChange((next) => {
    on = next.archive.afterMerge
    archiver.evaluateAll()
  })
  void window.tr.settings.get().then((initial) => {
    on = initial.archive.afterMerge
    archiver.evaluateAll()
  })

  for (const [worktree, status] of Object.entries(usePullRequests.getState().byWorktree)) archiver.pr(worktree, status.pr)
  const offPr = usePullRequests.subscribe((s, prev) => {
    if (s.byWorktree === prev.byWorktree) return
    for (const [worktree, status] of Object.entries(s.byWorktree)) {
      if (status !== prev.byWorktree[worktree]) archiver.pr(worktree, status.pr)
    }
  })
  const offRuns = useGitRuns.subscribe((s, prev) => {
    for (const [worktree, push] of Object.entries(s.basePushes)) {
      if (push !== prev.basePushes[worktree]) archiver.basePush(worktree, push)
    }
    if (s.running !== prev.running || s.approving !== prev.approving) archiver.evaluateAll()
  })
  const offWorkspace = useWorkspace.subscribe((s, prev) => {
    if (s.sessions !== prev.sessions || s.worktrees !== prev.worktrees) archiver.evaluateAll()
  })
  return () => {
    started = false
    archiver.stop()
    offSettings()
    offPr()
    offRuns()
    offWorkspace()
  }
}
